import Foundation
import ReliefCore

@main
enum ReliefAgent {
    static func main() async {
        let store = RuleStore()
        do {
            var rules = try await store.loadRules()
            let now = Date()
            let power = SystemPowerState.current
            let evaluator = RuleScheduleEvaluator()
            var changed = false

            for index in rules.indices {
                var rule = rules[index]
                guard evaluator.isDue(rule, now: now) else { continue }
                guard rule.runOnBattery || !power.isOnBattery else { continue }
                guard rule.runInLowPowerMode || !power.isLowPowerModeEnabled else { continue }

                let candidates = await CleanupEngine().scanCandidates(for: rule, now: now)
                let run = CleanupEngine().execute(rule: rule, candidates: candidates, now: now)
                try await store.appendHistory(run)
                rule.lastRunAt = now
                rule.updatedAt = now
                rules[index] = rule
                changed = true
            }
            if changed {
                try await store.saveRules(rules)
            }
        } catch {
            fputs("ReliefAgent: \(error.localizedDescription)\n", stderr)
            Foundation.exit(1)
        }
    }
}

