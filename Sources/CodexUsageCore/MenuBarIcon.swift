import AppKit

public enum MenuBarIcon {
    // OpenAI mark from CodexBar's ProviderIcon-codex.svg; see docs/CodexBar-LICENSE.txt.
    // The SVG viewBox trims its original padding so the mark fills the menu bar slot.
    @MainActor public static let image: NSImage? = {
        guard let url = Bundle.module.url(forResource: "CodexMenuBar", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "Codex"
        return image
    }()
}
