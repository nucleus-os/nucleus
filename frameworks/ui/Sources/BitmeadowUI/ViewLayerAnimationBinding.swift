internal import Layers

extension ViewLayerPublisher {
    func publishAnimations(
        snapshot: ViewLayerSnapshot,
        state: inout VisualLayerCache,
        transaction: inout LayerTransaction,
        didMutate: inout Bool,
        metrics: inout ViewPublicationMetrics
    ) {
        for request in snapshot.animationRequests
        where request.generation > state.animationGeneration {
            switch request.operation {
            case .add(let animation):
                transaction.mutations.append(
                    .animationAdded(
                        layer: state.layer.id,
                        animation))
            case .remove(let keyPath):
                transaction.mutations.append(
                    .animationRemoved(
                        layer: state.layer.id,
                        keyPath))
            }
            state.animationGeneration = max(
                state.animationGeneration,
                request.generation)
            didMutate = true
            metrics.animationRequests &+= 1
        }
    }

    func bindTransactionCompletions(
        _ handles: [TransactionCompletionHandle],
        to transaction: inout LayerTransaction
    ) -> PresentationCompletionToken? {
        guard !handles.isEmpty else { return nil }
        let token = context.runtimeHost.presentationCompletions.register { result in
            let outcome = TransactionOutcome(result)
            for handle in handles {
                handle.resolve(outcome)
            }
        }
        transaction.completionToken = token.rawValue
        return token
    }

    func resolveRejectedCompletions(
        snapshots: [ViewLayerSnapshot],
        transactionToken: PresentationCompletionToken?,
        handles: [TransactionCompletionHandle]
    ) {
        // Paint preparation can fail before any animation reaches the journal.
        // Retire the captured additions before a callback can publish again.
        let completions = semanticContext?.runtimeHost.presentationCompletions
        var rejected: [UInt64] = []
        for snapshot in snapshots {
            for request in snapshot.animationRequests {
                guard case .add(let animation) = request.operation,
                    animation.completionToken != 0
                else { continue }
                let animations = snapshot.view.animations
                if animations?.requests[animation.keyPath]?.generation == request.generation {
                    animations?.requests[animation.keyPath] = nil
                }
                rejected.append(animation.completionToken)
            }
        }
        for token in rejected {
            completions?.resolve(rawToken: token, result: .failed)
        }
        if let transactionToken {
            context.runtimeHost.presentationCompletions.resolve(
                transactionToken,
                result: .failed)
        } else {
            for handle in handles {
                handle.resolve(.failed)
            }
        }
    }
}
