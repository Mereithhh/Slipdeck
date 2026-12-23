import AppKit

// Controlled intervals between generated changes avoid tying the workload to the timer phase.
final class Timing {
    let engine: Engine
    var start: UInt64 = 0
    var samples = [Double]()
    let step: TimeInterval
    init(engine: Engine, step: TimeInterval) {
        self.engine = engine
        self.step = step
    }
    func begin() {
        guard engine.lab else { exit(2) }
        engine.active = true
        engine.seen = engine.board.changeCount
        engine.labCaptured = { [self] in
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            samples.append(ms)
            if samples.count == 60 {
                let sorted = samples.sorted()
                print(
                    "poll", Int(step * 1000), "ms, 60 changes to commit p50/p95/p99", sorted[29], sorted[56],
                    sorted[59])
                engine.board.releaseGlobally()
                exit(0)
            }
            schedule()
        }
        engine.startTimer(step)
        DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
            print("capture test timed out")
            exit(1)
        }
        schedule()
    }
    private func schedule() {
        let delay = Double((samples.count * 73) % 199 + 24) / 1000
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            engine.board.clearContents()
            engine.board.setString("Generated timer fixture \(samples.count)", forType: .string)
            start = DispatchTime.now().uptimeNanoseconds
        }
    }
}
