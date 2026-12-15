import NucleusFoundation

let frame = Rect(x: 2, y: 3, width: 40, height: 20)
precondition(frame.insetBy(dx: 4, dy: 5) == Rect(x: 6, y: 8, width: 32, height: 10))
print("Headless geometry verified")
