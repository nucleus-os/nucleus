internal import BitmeadowUI

/// A virtualized collection exports only the items its viewport shows and
/// says that it manages its descendants. Its items come first among its
/// children, so that an item's child index is its position.
extension AtSPIService {
    func object(at path: String) -> AtSPIExportedObject? {
        if let object = model.objects[path] { return object }
        return AtSPIExportModel.id(for: path)
            .flatMap { collections?.unpublishedNode(for: $0) }
            .map { model.object(describing: $0) }
    }

    /// The children of a collection that are not its items.
    private func otherChildPaths(of object: AtSPIExportedObject) -> [String] {
        object.childPaths.filter { model.objects[$0]?.itemIndex == nil }
    }

    func childCount(of object: AtSPIExportedObject) -> Int {
        guard let items = object.itemCount else { return object.childPaths.count }
        return items + otherChildPaths(of: object).count
    }

    func childPaths(of object: AtSPIExportedObject) -> [String] {
        guard object.itemCount != nil, let id = object.id else { return object.childPaths }
        return (collections?.itemIDs(of: id) ?? []).map(AtSPIExportModel.path)
            + otherChildPaths(of: object)
    }

    func childPath(at index: Int, of object: AtSPIExportedObject) -> String? {
        guard index >= 0 else { return nil }
        var paths = object.childPaths
        var index = index
        if let items = object.itemCount, let id = object.id {
            if index < items {
                return collections?.itemID(at: index, of: id).map(AtSPIExportModel.path)
            }
            paths = otherChildPaths(of: object)
            index -= items
        }
        return paths.indices.contains(index) ? paths[index] : nil
    }

    func indexInParent(of object: AtSPIExportedObject) -> Int? {
        if let index = object.itemIndex { return index }
        guard let parent = object.parentPath.flatMap({ model.objects[$0] }) else { return nil }
        guard let items = parent.itemCount else {
            return parent.childPaths.firstIndex(of: object.path)
        }
        return otherChildPaths(of: parent).firstIndex(of: object.path).map { items + $0 }
    }

    func selectedChildPaths(of object: AtSPIExportedObject) -> [String] {
        if object.itemCount != nil, let id = object.id {
            return (collections?.selectedItemIDs(of: id) ?? []).map(AtSPIExportModel.path)
        }
        return object.childPaths.filter { model.objects[$0].map(isSelected) == true }
    }
}
