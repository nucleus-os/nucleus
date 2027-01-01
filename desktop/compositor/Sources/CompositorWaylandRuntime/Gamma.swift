// zwlr_gamma_control_manager_v1 on the router. Lets a privileged client take over
// an output's gamma ramp (night-light / calibration tools). The router owns the
// gamma_size advertisement, the one-controller-per-output arbitration, and reading
// the ramps off the client fd; the delegate says which outputs take a ramp and
// shows each output through its own.
//
// A new control for an output preempts
// the previous one (which receives `failed`); destroying the active control
// restores the output's default gamma.

import Glibc
import BitmeadowGraphics
import WaylandServer
import WaylandServerDispatch

private enum GammaRampReader {
    static func read(fileDescriptor: Int32) -> OutputGammaRamp? {
        let size = OutputGammaRamp.size
        var metadata = stat()
        guard unsafe fstat(fileDescriptor, &metadata) == 0,
            metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
            Int(metadata.st_size) == size * 3 * MemoryLayout<UInt16>.stride
        else { return nil }

        var values = [UInt16](repeating: 0, count: size * 3)
        let readSucceeded = values.withUnsafeMutableBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return false }
            var consumed = 0
            while consumed < bytes.count {
                let result = unsafe pread(
                    fileDescriptor,
                    baseAddress.advanced(by: consumed),
                    bytes.count - consumed,
                    off_t(consumed))
                if result > 0 {
                    consumed += result
                } else if result < 0 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        guard readSucceeded else { return nil }
        return OutputGammaRamp(
            red: Array(values[0..<size]),
            green: Array(values[size..<(size * 2)]),
            blue: Array(values[(size * 2)..<(size * 3)]))
    }
}

@MainActor
protocol GammaControlDelegate: AnyObject {
    /// Whether `output` can show its frames through a ramp.
    func takesGammaRamp(_ output: WlOutput) -> Bool
    /// Show `output` through `ramp` until told otherwise, across changes of
    /// its mode; nil shows it as it is.
    func setGammaRamp(_ ramp: OutputGammaRamp?, on output: WlOutput)
}

@MainActor
@safe final class ZwlrGammaControlManager {
    weak var delegate: (any GammaControlDelegate)?
    /// The active control per output (output identity → control).
    private var controls =
        WeakObjectMap<ObjectIdentifier, ZwlrGammaControl>()

    /// Show `output` through `ramp` if `control` still controls it.
    fileprivate func apply(
        _ ramp: OutputGammaRamp, from control: ZwlrGammaControl, to output: WlOutput?
    ) -> Bool {
        guard let output, controls.value(forKey: ObjectIdentifier(output)) === control
        else { return false }
        delegate?.setGammaRamp(ramp, on: output)
        return true
    }

    /// `control` failed or is gone: restore `output`'s gamma, unless a newer
    /// control has it.
    fileprivate func controlEnded(_ control: ZwlrGammaControl, output: WlOutput?) {
        guard let output else { return }
        let key = ObjectIdentifier(output)
        guard controls.value(forKey: key) === control else { return }
        controls.removeValue(forKey: key)
        delegate?.setGammaRamp(nil, on: output)
    }

    func outputRemoved(_ output: WlOutput) {
        controls.removeValue(forKey: ObjectIdentifier(output))?.refuse()
        delegate?.setGammaRamp(nil, on: output)
    }
}

// get_gamma_control(id, output). The manager is its own resource owner (owner: me on bind).
extension ZwlrGammaControlManager: ZwlrGammaControlManagerV1Requests {
    func getGammaControl(
        _ request: WaylandRequest<ZwlrGammaControlManagerV1Server>,
        id: WlNewId<ZwlrGammaControlV1Server>,
        output outputRes: WaylandBorrowedObject<WlOutputServer>
    ) {
        let output = outputRes.output
        _ = id.create(
            owner: { handle in
                ZwlrGammaControl(resource: handle, manager: self, output: output)
            },
            installed: { control in
                guard let output, self.delegate?.takesGammaRamp(output) == true else {
                    control.refuse()
                    return
                }
                let key = ObjectIdentifier(output)
                let previous = self.controls.value(forKey: key)
                self.controls.insert(control, forKey: key)
                previous?.refuse()
                control.resource.sendGammaSize(size: UInt32(OutputGammaRamp.size))
            })
    }
}

/// zwlr_gamma_control_v1 owner (Rule 9). Reads ramps off the client fd and applies
/// them; restores default gamma on destroy if still the active control.
@MainActor
@safe final class ZwlrGammaControl {
    private weak var manager: ZwlrGammaControlManager?
    private weak var output: WlOutput?
    fileprivate let resource: WaylandResourceHandle<ZwlrGammaControlV1Server>
    /// What the client pays for the ramp its output shows.
    private var storage: WaylandCharge?
    private var readInFlight = false
    private var failed = false

    init(
        resource: WaylandResourceHandle<ZwlrGammaControlV1Server>,
        manager: ZwlrGammaControlManager,
        output: WlOutput?
    ) {
        self.resource = resource
        self.manager = manager
        self.output = output
    }

    isolated deinit { manager?.controlEnded(self, output: output) }

    /// Tell the client it failed, once: its output takes no ramp, left, or
    /// has a newer control.
    fileprivate func refuse() {
        guard !failed else { return }
        failed = true
        storage = nil
        resource.sendFailed()
    }

    private func fail() {
        manager?.controlEnded(self, output: output)
        refuse()
    }

    private func finishedReading(_ ramp: OutputGammaRamp?, storage: WaylandCharge) {
        readInFlight = false
        guard !failed else { return }
        guard let ramp, manager?.apply(ramp, from: self, to: output) == true else {
            fail()
            return
        }
        self.storage = storage
    }
}

// set_gamma(fd): the fd holds 3 * size host-endian uint16 ramps (R, G, B).
extension ZwlrGammaControl: ZwlrGammaControlV1Requests {
    func setGamma(
        _ request: WaylandRequest<ZwlrGammaControlV1Server>,
        fd: consuming WaylandOwnedFileDescriptor
    ) {
        guard !failed, !readInFlight else {
            fail()
            return
        }
        readInFlight = true
        // The file's values, and the channels made from them.
        let byteCount = OutputGammaRamp.size * 3 * MemoryLayout<UInt16>.stride * 2
        guard
            request.readFile(
                fd, reserving: byteCount, ordered: false,
                work: { GammaRampReader.read(fileDescriptor: $0) },
                finish: { [weak self] _, ramp, storage in
                    self?.finishedReading(ramp, storage: storage)
                })
        else {
            readInFlight = false
            fail()
            return
        }
    }
}
