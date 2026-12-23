internal import Layers
package import NucleusAnimation

/// What a property of a view follows: the presented properties of other views,
/// through an expression. A followed view that goes away, or is not shown,
/// leaves the property at the view's own value.
struct ViewPropertyLink: ~Sendable {
    struct Source: ~Sendable {
        weak var view: View?
        var property: LinkedProperty
    }

    var sources: [Source]
    var expression: PropertyExpression

    static func == (one: Self, other: Self) -> Bool {
        one.expression == other.expression && one.sources.count == other.sources.count
            && zip(one.sources, other.sources).allSatisfy {
                $0.view === $1.view && $0.property == $1.property
            }
    }
}

extension View {
    /// Let the renderer keep `property` at what `expression` makes of other
    /// views' presented properties, in every frame and with no further UI
    /// work. `expression` numbers its inputs in the order of `sources`.
    ///
    /// The view's own value does not change. Give it the same value, so that
    /// hit testing and semantics agree with what is shown.
    package func link(
        _ property: LinkedProperty, to expression: PropertyExpression,
        following sources: [(view: View, property: LinkedProperty)]
    ) {
        precondition(
            sources.count <= PropertyLink.maximumInputs
                && sources.allSatisfy(\.property.canBeFollowed)
                && expression.isValid(inputs: sources.count),
            "a link needs a bounded expression over properties that can be followed")
        let link = ViewPropertyLink(
            sources: sources.map { ViewPropertyLink.Source(view: $0.view, property: $0.property) },
            expression: expression)
        if let current = propertyLinks[property], current == link { return }
        propertyLinks[property] = link
        recordMutation(.animation)
    }

    /// Show the view's own value of `property` again.
    package func unlink(_ property: LinkedProperty) {
        guard propertyLinks[property] != nil else { return }
        propertyLinks[property] = nil
        recordMutation(.animation)
    }
}

extension ViewLayerPublisher {
    struct PublishedLinks: ~Sendable {
        weak var view: View?
        var links: [LinkedProperty: PropertyLink]
    }

    /// Append what changed in the links of the published views, and return the
    /// links as they then are. Links name layers, so a layer that came or went
    /// can change the link of a view that did not.
    func publishLinks(
        snapshots: [ViewLayerSnapshot],
        layersChanged: Bool,
        cacheDelta: PublicationCacheDelta,
        transaction: inout LayerTransaction
    ) -> [ViewID: PublishedLinks] {
        var published = linkedViews
        var candidates: [ViewID: View] = [:]
        for snapshot in snapshots
        where !snapshot.view.propertyLinks.isEmpty
            || published[snapshot.viewID] != nil
        {
            candidates[snapshot.viewID] = snapshot.view
        }
        if layersChanged {
            for (id, entry) in published {
                guard let view = entry.view, cacheDelta.visual(id, base: visualLayers) != nil
                else {
                    published[id] = nil
                    continue
                }
                candidates[id] = view
            }
        }
        for id in candidates.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let view = candidates[id],
                let layer = cacheDelta.visual(id, base: visualLayers)?.layer
            else { continue }
            var links: [LinkedProperty: PropertyLink] = [:]
            for (property, link) in view.propertyLinks {
                let inputs = link.sources.compactMap { source in
                    source.view.flatMap { cacheDelta.visual($0.id, base: visualLayers) }.map {
                        PropertyLink.Input(layer: $0.layer.id.rawValue, property: source.property)
                    }
                }
                guard inputs.count == link.sources.count else { continue }
                links[property] = PropertyLink(inputs: inputs, expression: link.expression)
            }
            let old = published[id]?.links ?? [:]
            for property in LinkedProperty.allCases where old[property] != links[property] {
                transaction.mutations.append(
                    .linkChanged(layer: layer.id, property, links[property]))
            }
            published[id] = links.isEmpty ? nil : PublishedLinks(view: view, links: links)
        }
        return published
    }
}
