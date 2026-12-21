// Task 0243: scores time-left candidates on a reading-session export.
// Built and run by scripts/reading-eval.sh; see docs/subsystems/reading-time-estimate.md.
import Foundation

typealias Tuning = ReadingSpeedEstimator.Tuning

func tuned(_ change: (inout Tuning) -> Void) -> Tuning {
    var t = Tuning.standard
    change(&t)
    return t
}

let args = CommandLine.arguments
let path = args.dropFirst().first { !$0.hasPrefix("--") }
let text: String
if let path {
    guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
        print("usage: reading-eval [sessions.csv] [--grid]  (no file: the synthetic fixture)")
        exit(2)
    }
    text = contents
} else {
    text = ReadingTimeReplay.syntheticFixture
}
let sessions = ReadingSessionCSV.parse(text)
let books = Set(sessions.map(\.book)).count
print("sessions: \(sessions.count), books: \(books)\n")

let candidates: [any ReplayPaceModel] = [
    LegacyPaceModel(),
    CurrentPaceModel(name: "new (0243 standard)"),
    CurrentPaceModel(name: "- no shrinkage (book ?? global)", tuning: tuned { $0.shrink = false }),
    CurrentPaceModel(name: "- no Huber clip", tuning: tuned { $0.clipSpreads = 0 }),
    CurrentPaceModel(name: "- fixed 180 s idle cut", tuning: tuned { $0.adaptiveIdle = false }),
    CurrentPaceModel(name: "- no rise hold", holdRises: false),
    CurrentPaceModel(name: "- no mean-time correction", tuning: tuned { $0.meanTimeCorrection = 0 }),
    CurrentPaceModel(name: "- strong prior (40 pages)", tuning: tuned { $0.priorPages = 40 }),
    CurrentPaceModel(name: "- whole-book mean (window 10000)",
                     tuning: tuned { $0.bookWindow = 10_000; $0.globalWindow = 10_000 }),
    CurrentPaceModel(name: "- short window (book 20, global 60)",
                     tuning: tuned { $0.bookWindow = 20; $0.globalWindow = 60 }),
]

for mode in ReadingTimeReplay.PageTimes.allCases {
    var options = ReadingTimeReplay.Options()
    options.pageTimes = mode
    print("### page times: \(mode.rawValue)\n")
    print(ReadingTimeReplay.table(ReadingTimeReplay.compare(candidates, sessions: sessions, options: options)))
    print("")
}

if args.contains("--grid") {
    // Every combination, scored by the sum of the three error medians over the
    // three page-time modes; prints the best 25 with p90 turn jump / label changes.
    print("### grid: book window x global scale, prior pages, clip, idle factor, mean-time correction\n")
    var rows: [(name: String, total: Double, scores: [ReadingTimeReplay.Score])] = []
    for window in [40, 120, 250, 500, 1_000] {
        for globalScale in [1, 3] {
            for prior in [5.0, 10, 20, 40] {
                for clip in [1.0, 1.5, 2.0] {
                    for idle in [3.0, 4.0, 6.0] {
                        for correction in [0.0, 1.0] {
                            let t = tuned {
                                $0.bookWindow = window
                                $0.globalWindow = window * globalScale
                                $0.priorPages = prior
                                $0.clipSpreads = clip
                                $0.idleFactor = idle
                                $0.meanTimeCorrection = correction
                            }
                            let name = "w\(window)x\(globalScale) k\(Int(prior)) c\(clip) i\(idle) m\(correction)"
                            let scores = ReadingTimeReplay.PageTimes.allCases.map { mode in
                                var options = ReadingTimeReplay.Options()
                                options.pageTimes = mode
                                return ReadingTimeReplay.score(
                                    CurrentPaceModel(name: name, tuning: t), sessions: sessions, options: options).0
                            }
                            let total = scores.reduce(0) { $0 + $1.session + $1.chunk + $1.remaining }
                            rows.append((name, total, scores))
                        }
                    }
                }
            }
        }
    }
    rows.sort { $0.total < $1.total }
    for row in rows.prefix(25) {
        let jumps = row.scores.map { String(format: "%.0f/%.1f", $0.p90TurnJump, $0.labelChanges) }
        print(String(format: "%.3f", row.total), row.name, jumps.joined(separator: " "))
    }
    print("worst:")
    for row in rows.suffix(3) { print(String(format: "%.3f", row.total), row.name) }
}
