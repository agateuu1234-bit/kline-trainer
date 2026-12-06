import Testing

@Suite("Binding 词法作用域分析器 guard 分支回归")
struct BindingLexicalScopeAnalyzerTests {

    @Test("Binding 词法分析器：guard 条件含嵌套闭包与后续条件引用前序绑定")
    func guardConditionNestedClosureAndSubsequentConditionSelfTest() {
        let badGuardClosureThenElseCapture = """
        struct S: View {
            let onMutate: (Bool) -> Void
            let check: (() -> Bool) -> Bool
            var body: some View {
                let cur = true; let cand: ((Bool) -> Void)? = nil; let matches = check
                Toggle(isOn: Binding(get: { cur }, set: { val in
                    guard matches({ flag in flag }), let onMutate = cand else { onMutate(val); return }
                    _ = onMutate
                }))
            }
        }
        """
        let badClosureViolations = SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(
            in: badGuardClosureThenElseCapture, fileLabel: "badGuardClosureThenElseCapture"
        )
        #expect(badClosureViolations.count == 1 && badClosureViolations[0].contains("onMutate"))

        let goodGuardClosureThenAfterElse = """
        struct S: View {
            let onMutate: (Bool) -> Void
            let check: (() -> Bool) -> Bool
            var body: some View {
                let cur = true; let cand: ((Bool) -> Void)? = onMutate; let matches = check
                Toggle(isOn: Binding(get: { cur }, set: { val in
                    guard matches({ flag in flag }), let mutate = cand else { return }
                    mutate(val)
                }))
            }
        }
        """
        #expect(SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(in: goodGuardClosureThenAfterElse, fileLabel: "goodGuardClosureThenAfterElse").isEmpty)

        let badGuardTrailingClosureElseCapture = """
        struct S: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let cur = true; let cand: ((Bool) -> Void)? = nil
                Toggle(isOn: Binding(get: { cur }, set: { val in
                    guard [val].contains { flag in flag }, let onMutate = cand else { onMutate(val); return }
                    _ = onMutate
                }))
            }
        }
        """
        let badTrailingViolations = SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(
            in: badGuardTrailingClosureElseCapture, fileLabel: "badGuardTrailingClosureElseCapture"
        )
        #expect(badTrailingViolations.count == 1 && badTrailingViolations[0].contains("onMutate"))

        let goodGuardTrailingClosureAfterElse = """
        struct S: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let cur = true; let cand: ((Bool) -> Void)? = onMutate
                Toggle(isOn: Binding(get: { cur }, set: { val in
                    guard [val].contains { flag in flag }, let mutate = cand else { return }
                    mutate(val)
                }))
            }
        }
        """
        #expect(SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(in: goodGuardTrailingClosureAfterElse, fileLabel: "goodGuardTrailingClosureAfterElse").isEmpty)

        let goodGuardSubsequentCondition = """
        struct S: View {
            let onMutate: (Bool) -> Void
            var body: some View {
                let cur = true; let candidate: Bool? = true; let mutate = onMutate
                Toggle(isOn: Binding(get: { cur }, set: { val in
                    guard let flag = candidate, flag else { return }
                    mutate(val)
                }))
            }
        }
        """
        #expect(SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(in: goodGuardSubsequentCondition, fileLabel: "goodGuardSubsequentCondition").isEmpty)

        let goodGuardSubsequentClosureCondition = """
        struct S: View {
            let onMutate: (Bool) -> Void
            let check: (() -> Bool) -> Bool
            var body: some View {
                let cur = true; let candidate: Bool? = true; let mutate = onMutate; let matches = check
                Toggle(isOn: Binding(get: { cur }, set: { val in
                    guard let flag = candidate, matches({ _ in flag }) else { return }
                    mutate(val)
                }))
            }
        }
        """
        #expect(SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(in: goodGuardSubsequentClosureCondition, fileLabel: "goodGuardSubsequentClosureCondition").isEmpty)

        let badGuardSelfInitCapture = """
        struct S: View {
            let onMutate: ((Bool) -> Void)?
            var body: some View {
                let cur = true
                Toggle(isOn: Binding(get: { cur }, set: { _ in
                    guard let onMutate = onMutate else { return }
                    _ = onMutate
                }))
            }
        }
        """
        let badSelfInitViolations = SettingsChartIndicatorsSourceGuardTests.validateBindingCalls(
            in: badGuardSelfInitCapture, fileLabel: "badGuardSelfInitCapture"
        )
        #expect(badSelfInitViolations.count == 1 && badSelfInitViolations[0].contains("onMutate"))
    }
}
