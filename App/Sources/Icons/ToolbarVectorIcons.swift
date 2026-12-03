import SwiftUI

/// Clean-room SwiftUI vector icons matching the visual silhouettes of the Notability 16.15 floating pill toolbar.
public enum ToolbarVectorIcon: View {
    case pen
    case pencil
    case highlighter
    case eraser
    case lasso
    case shapes
    case pageManager
    case textBox
    case insertMedia
    case ruler
    case pointer
    case tape
    case panHand
    case audioMic
    case settingsGear

    public var body: some View {
        switch self {
        case .pen:
            Image(systemName: "applepencil.tip")
                .font(.system(size: 17, weight: .medium))
        case .pencil:
            Image(systemName: "pencil")
                .font(.system(size: 17, weight: .medium))
        case .highlighter:
            Image(systemName: "highlighter")
                .font(.system(size: 17, weight: .medium))
        case .eraser:
            Image(systemName: "eraser.line.dashed.fill")
                .font(.system(size: 17, weight: .medium))
        case .lasso:
            Image(systemName: "lasso")
                .font(.system(size: 17, weight: .medium))
        case .shapes:
            Image(systemName: "square.on.circle")
                .font(.system(size: 16, weight: .medium))
        case .pageManager:
            Image(systemName: "doc.text")
                .font(.system(size: 16, weight: .medium))
        case .textBox:
            Text("Tt")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
        case .insertMedia:
            Image(systemName: "plus.circle")
                .font(.system(size: 17, weight: .medium))
        case .ruler:
            Image(systemName: "ruler")
                .font(.system(size: 16, weight: .medium))
        case .pointer:
            Image(systemName: "wand.and.rays")
                .font(.system(size: 16, weight: .medium))
        case .tape:
            Image(systemName: "bandage")
                .font(.system(size: 16, weight: .medium))
        case .panHand:
            Image(systemName: "hand.raised")
                .font(.system(size: 16, weight: .medium))
        case .audioMic:
            Image(systemName: "mic")
                .font(.system(size: 16, weight: .medium))
        case .settingsGear:
            Image(systemName: "gearshape")
                .font(.system(size: 16, weight: .medium))
        }
    }
}
