import NeoBiliDomain

@main enum CardAnimationRegression {
    static func main() {
        let entering: Set<VideoCardAnimationSource> = [.recommendation, .search, .favorites, .history, .watchLater, .live]
        let exiting: Set<VideoCardAnimationSource> = [.recommendation, .space, .favorites, .history, .watchLater, .live]
        for source in VideoCardAnimationSource.allCases {
            precondition(CardAnimationSettings.supports(category: .video, phase: .enter, source: source) == entering.contains(source))
            precondition(CardAnimationSettings.supports(category: .video, phase: .exit, source: source) == exiting.contains(source))
        }
        precondition(CardAnimationSettings.supports(category: .dynamic, phase: .exit, source: nil))
        precondition(!CardAnimationSettings.supports(category: .dynamic, phase: .enter, source: nil))
        print("PASS  Video and dynamic cards respect supported animation phases")
    }
}
