import Glibc
import LinuxReactor
import ShellAuth
internal import ShellServices
import WindowClientProcessC
internal import BitmeadowUI
internal import WindowClientInput
import WindowClientPasteboard
import WindowClientRuntime

@MainActor
extension ShellHost {
    func makeReactorWaitPlan(
        nowNanoseconds: UInt64
    ) -> ShellReactorWaitPlan {
        var deadlines = BitmeadowWindowClientDeadlineSet()
        deadlines.add(
            relativeNanoseconds:
                inputRouter?.nanosecondsUntilNextRepeat(nowNs: nowNanoseconds))
        deadlines.add(
            relativeNanoseconds:
                inputScene?.nanosecondsUntilToolTip(
                    atNanoseconds: nowNanoseconds))
        if let clockDeadline = nextClockUpdateNanoseconds {
            deadlines.add(
                relativeNanoseconds:
                    clockDeadline > nowNanoseconds
                    ? clockDeadline - nowNanoseconds
                    : 0)
        }

        let authDescriptors = authenticator?.pollDescriptors ?? []
        let pasteboardDescriptors = pasteboardAdapter?.pollDescriptors ?? []
        let dragDescriptors = dragDropAdapter?.pollDescriptors ?? []
        var interests: [LinuxReactorInterest] = []
        interests.reserveCapacity(
            8 + pasteboardDescriptors.count + dragDescriptors.count)
        interests.append(
            LinuxReactorInterest(
                token: Self.reactorToken(.display),
                fileDescriptor: client.eventFD,
                events: Int16(POLLIN),
                mode: .multishot))
        interests.append(
            LinuxReactorInterest(
                token: Self.reactorToken(.exitSignal),
                fileDescriptor: exitSignalFD,
                events: Int16(POLLIN),
                mode: .multishot))
        interests.append(
            LinuxReactorInterest(
                token: Self.reactorToken(.renderWake),
                fileDescriptor: renderWake.fileDescriptor,
                events: Int16(POLLIN),
                mode: .multishot))
        if let configurationChannel {
            // A configuration acknowledgment consumes its reply on this
            // socket. Rearm after dispatch so that reply cannot wake a
            // second, blocking read.
            interests.append(
                LinuxReactorInterest(
                    token: Self.reactorToken(.configService),
                    fileDescriptor: configurationChannel.fileDescriptor,
                    events: Int16(POLLIN)))
        }
        if let policyChannel {
            interests.append(
                LinuxReactorInterest(
                    token: Self.reactorToken(.shellPolicy),
                    fileDescriptor: policyChannel.fileDescriptor,
                    events: Int16(POLLIN),
                    mode: .multishot))
        }
        for descriptor in authDescriptors {
            interests.append(
                LinuxReactorInterest(
                    token: Self.reactorToken(
                        descriptor.source == .response
                            ? .authenticationResponse
                            : .authenticationProcess),
                    fileDescriptor: descriptor.fileDescriptor,
                    events: Int16(POLLIN)))
        }
        deadlines.add(
            relativeNanoseconds:
                authenticator?.nanosecondsUntilDeadline(
                    nowNanoseconds: nowNanoseconds))
        appendLinuxReactorInterest(
            power,
            token: Self.reactorToken(.systemBus),
            interests: &interests,
            deadlines: &deadlines)
        appendLinuxReactorInterest(
            accessibilityAdapter,
            token: Self.reactorToken(.accessibility),
            interests: &interests,
            deadlines: &deadlines)
        appendLinuxReactorInterest(
            environmentAdapter,
            token: Self.reactorToken(.environment),
            interests: &interests,
            deadlines: &deadlines)
        for descriptor in pasteboardDescriptors {
            interests.append(
                LinuxReactorInterest(
                    token: Self.reactorToken(
                        .pasteboardTransfer,
                        instance: descriptor.token),
                    fileDescriptor: descriptor.fileDescriptor,
                    events: descriptor.events))
        }
        for descriptor in dragDescriptors {
            interests.append(
                LinuxReactorInterest(
                    token: Self.reactorToken(
                        .dragTransfer,
                        instance: descriptor.token),
                    fileDescriptor: descriptor.fileDescriptor,
                    events: descriptor.events))
        }
        deadlines.add(
            relativeNanoseconds:
                pasteboardAdapter?.nanosecondsUntilTransferDeadline(
                    nowNanoseconds: nowNanoseconds))
        deadlines.add(
            relativeNanoseconds:
                dragDropAdapter?.nanosecondsUntilTransferDeadline(
                    nowNanoseconds: nowNanoseconds))

        return ShellReactorWaitPlan(
            interests: interests,
            timeoutNanoseconds: deadlines.earliestNanoseconds)
    }

    func dispatchReactorBatch(
        _ batch: LinuxReactorBatch,
        nowNanoseconds: UInt64
    ) -> ShellReactorBatchOutcome {
        var outcome = ShellReactorBatchOutcome()
        var displayReturnedEvents: Int16 = 0
        for event in batch.events
        where
            event.token >> Self.reactorKindShift == ReactorKind.display.rawValue
        {
            displayReturnedEvents |=
                event.failureCode == nil
                ? event.returnedEvents
                : Int16(POLLERR)
        }
        let displayResult = BitmeadowWindowClientPollResult(revents: displayReturnedEvents)

        // A render wake can win the poll race with input preceding its
        // tick. Claim one ordered delivery snapshot before the UI frame.
        let displayDispatch = client.dispatchEvents()
        if displayResult.isTerminal || displayDispatch < 0 {
            client.markCompositorDisconnected()
            Self.log.error("bitmeadow-shell: Wayland dispatch failed")
            outcome.shouldStop = true
        } else if displayDispatch > 0 || displayResult.isReadable {
            outcome.hadHostEvent = true
            requestRender()
        }

        for event in batch.events {
            guard
                let kind = ReactorKind(
                    rawValue: event.token >> Self.reactorKindShift)
            else { continue }
            let instance = event.token & Self.reactorInstanceMask
            let result = BitmeadowWindowClientPollResult(
                revents: event.failureCode == nil
                    ? event.returnedEvents
                    : Int16(POLLERR))
            switch kind {
            case .display:
                continue
            case .exitSignal:
                if result.isTerminal || result.isReadable {
                    _ = bitmeadow_window_client_consume_exit_signal(exitSignalFD)
                    outcome.shouldStop = true
                }
            case .renderWake:
                if result.isTerminal {
                    Self.log.error("bitmeadow-shell: renderer wake source failed")
                    outcome.shouldStop = true
                } else if result.isReadable, renderWake.drain() {
                    outcome.hadHostEvent = true
                    requestRender()
                }
            case .authenticationResponse, .authenticationProcess:
                if result.isInvalid || result.hasError {
                    authenticator?.failPendingAttempt(
                        "Authentication helper descriptor failed")
                    outcome.hadHostEvent = true
                    requestRender()
                } else if result.isReadable || result.isHungUp {
                    authenticator?.process(
                        kind == .authenticationResponse
                            ? .response
                            : .process,
                        nowNanoseconds: nowNanoseconds)
                    outcome.hadHostEvent = true
                    requestRender()
                }
            case .systemBus:
                outcome.processedSystemBus = true
                outcome.hadHostEvent =
                    processLinuxReactorSource(
                        power, result: result, failureOperation: "system bus descriptor closed")
                    || outcome.hadHostEvent
            case .accessibility:
                outcome.processedAccessibility = true
                // A question is about what the display shows now.
                if inputScene?.catchUpWithDisplay() == true { accessibilityBridge?.publish() }
                outcome.hadHostEvent =
                    processLinuxReactorSource(
                        accessibilityAdapter,
                        result: result,
                        failureOperation: "accessibility bus descriptor closed")
                    || outcome.hadHostEvent
            case .environment:
                outcome.processedEnvironment = true
                outcome.hadHostEvent =
                    processLinuxReactorSource(
                        environmentAdapter,
                        result: result,
                        failureOperation:
                            "desktop settings portal descriptor closed")
                    || outcome.hadHostEvent
            case .pasteboardTransfer:
                pasteboardAdapter?.processPollResult(
                    token: instance,
                    result: result,
                    nowNanoseconds: nowNanoseconds)
                outcome.hadHostEvent = true
            case .dragTransfer:
                dragDropAdapter?.processPollResult(
                    token: instance,
                    result: result,
                    nowNanoseconds: nowNanoseconds)
                outcome.hadHostEvent = true
            case .configService:
                if result.isTerminal {
                    Self.log.error(
                        "bitmeadow-shell: configuration service disconnected")
                    outcome.shouldStop = true
                } else if result.isReadable {
                    receiveConfigurationPublication()
                    outcome.hadHostEvent = true
                }
            case .shellPolicy:
                if result.isTerminal {
                    // The compositor holds the other end. One that shuts down
                    // closes it before the shell's Wayland connection.
                    Self.log.error(
                        "bitmeadow-shell: shell policy channel disconnected")
                    client.markCompositorDisconnected()
                    outcome.shouldStop = true
                } else if result.isReadable {
                    receiveShellPolicyPublication()
                    outcome.hadHostEvent = true
                }
            }
            if outcome.shouldStop { break }
        }
        authenticator?.processDeadline(nowNanoseconds: nowNanoseconds)
        return outcome
    }

    func receiveShellPolicyPublication() {
        guard let policyChannel else { return }
        do {
            let publication =
                try policyChannel.receivePublication()
            if publication.kind == .ready {
                policyReady = true
                applyShellPolicyPreferences()
                if publication.sessionLocked == true {
                    startsLocked = true
                    // A shell that cannot lock leaves the session blank and
                    // locked, as it found it.
                    if lockController?.lock() != true { reportReady() }
                }
            }
            if actionDispatcher.receive(publication) {
                requestRender()
            }
        } catch {
            Self.log.error(
                "bitmeadow-shell: invalid shell policy publication: \(error)")
            running = false
        }
    }

    func processUnsignaledReactorSources(
        after outcome: ShellReactorBatchOutcome
    ) -> Bool {
        var hadHostEvent = outcome.hadHostEvent
        if !outcome.processedSystemBus {
            hadHostEvent =
                processLinuxReactorSource(
                    power, result: nil, failureOperation: "system bus descriptor closed")
                || hadHostEvent
        }
        if !outcome.processedAccessibility {
            hadHostEvent =
                processLinuxReactorSource(
                    accessibilityAdapter,
                    result: nil,
                    failureOperation: "accessibility bus descriptor closed")
                || hadHostEvent
        }
        if !outcome.processedEnvironment {
            hadHostEvent =
                processLinuxReactorSource(
                    environmentAdapter,
                    result: nil,
                    failureOperation:
                        "desktop settings portal descriptor closed")
                || hadHostEvent
        }
        return hadHostEvent
    }

    func appendLinuxReactorInterest<Source: LinuxReactorSource>(
        _ source: Source?,
        token: UInt64,
        interests: inout [LinuxReactorInterest],
        deadlines: inout BitmeadowWindowClientDeadlineSet
    ) {
        guard let source else { return }
        deadlines.add(relativeMicroseconds: source.timeoutMicroseconds())
        let fileDescriptor = source.fileDescriptor
        let events = source.pollEvents
        guard
            BitmeadowWindowClientPollInterestPolicy.shouldRegister(
                fileDescriptor: fileDescriptor,
                events: events)
        else {
            return
        }
        interests.append(
            LinuxReactorInterest(
                token: token,
                fileDescriptor: fileDescriptor,
                events: events))
    }

    func processLinuxReactorSource<Source: LinuxReactorSource>(
        _ source: Source?,
        result: BitmeadowWindowClientPollResult?,
        failureOperation: String
    ) -> Bool {
        guard let source else { return false }
        if result?.isTerminal == true {
            source.transportDidFail(operation: failureOperation)
            return true
        }
        guard
            (result?.revents ?? 0) != 0
                || source.timeoutMicroseconds() == 0
        else { return false }
        if source.process() {
            requestRender()
        }
        return true
    }
}
