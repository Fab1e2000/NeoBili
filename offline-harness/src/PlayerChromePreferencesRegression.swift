import NeoBiliDomain

@main enum PlayerChromePreferencesRegression {
    static func main() {
        let fullScreen = PlayerChromeSettings.defaults(for: .fullScreen)
        precondition(PlayerChromeSettings.fullScreenHorizontalInset(fullScreen, safeArea: 62) == 62)
        precondition(PlayerChromeSettings.fullScreenHorizontalInset(fullScreen, safeArea: 0) == 16)
        let inline = PlayerChromeSettings.defaults(for: .inline)
        precondition(inline.horizontalInset == 8 && inline.topInset == 0 && inline.bottomInset == 0)
        print("PASS  Player chrome uses landscape safe areas and fixed inline margins")
    }
}
