import JavaScriptKit
#if TYPED_DOM
import DOM
#endif

// Exercise the same DOM operations with both clients. A second event after
// removal detects wrappers that create a different JavaScript function.
@_expose(wasm, "domProbe")
@c(domProbe)
@MainActor
public func domProbe() -> Int32 {
    let global = JSObject.global
    let document = global.document.object!
    precondition(document.noSuchMethod.function == nil)
    do {
        _ = try document.throwing.querySelector!("[")
        preconditionFailure("invalid selector accepted")
    } catch {
        precondition((error as? JSException)?.thrownValue.object?.name.string == "SyntaxError")
    }

    var calls: Int32 = 0
    let node = document.createElement!("button").object!
    let event = global.Event.function!.new("click")
    #if TYPED_DOM
    let page = Document(unsafelyWrapping: document)
    precondition(page.querySelector(selectors: "#missing") == nil)
    let button = EventTarget(unsafelyWrapping: node)
    let listener: EventListener = { _ in calls += 1 }
    button.addEventListener(type: "click", callback: listener)
    _ = node.dispatchEvent!(event)
    button.removeEventListener(type: "click", callback: listener)
    let handle = globalThis.requestAnimationFrame { _ in preconditionFailure("cancelled frame") }
    globalThis.cancelAnimationFrame(handle: handle)
    #else
    precondition(document.querySelector!("#missing").isNull)
    let listener = JSClosure { _ in calls += 1 }
    _ = node.addEventListener!("click", listener)
    _ = node.dispatchEvent!(event)
    _ = node.removeEventListener!("click", listener)
    let frame = JSOneshotClosure { _ in preconditionFailure("cancelled frame") }
    let handle = global.requestAnimationFrame!(frame)
    _ = global.cancelAnimationFrame!(handle)
    frame.release()
    #endif
    precondition(calls == 1)
    _ = node.dispatchEvent!(event)
    return calls
}
