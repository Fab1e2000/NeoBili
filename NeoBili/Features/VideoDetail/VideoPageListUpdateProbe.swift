#if NEOBILI_REGRESSION
/// Counts entries to the two production UIKit bridges in windowed regression tests.
@MainActor
enum VideoPageListUpdateProbe {
    static var onUpdate: ((VideoPageSection) -> Void)?
}
#endif
