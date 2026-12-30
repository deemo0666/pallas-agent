/// Counts that a feature was used at all: once a week, without how often or what for. Only the TestFlight build counts.
@MainActor
enum FeatureUse {
    static func note(_ feature: String) {
    }
}
