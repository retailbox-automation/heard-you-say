import SwiftUI

@main
struct HeardYouSayApp: App {
    @State private var model: WalkthroughModel
    private let options: LaunchOptions

    init() {
        let options = LaunchOptions()
        self.options = options
        _model = State(initialValue: AppBoot.makeModel(options: options))
    }

    var body: some Scene {
        WindowGroup {
            WalkthroughView(model: model, initialSheet: options.sheet)
        }
    }
}
