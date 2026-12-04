import NeoBiliDomain
import SwiftUI

extension EnvironmentValues {
    @Entry var videoCardAnimationSource: VideoCardAnimationSource? = nil
}

extension View {
    func videoCardAnimationSource(_ source: VideoCardAnimationSource) -> some View {
        environment(\.videoCardAnimationSource, source)
    }
}
