// Generated from DESIGN.md by scripts/design-system.py. Do not edit.
import SwiftUI
import AppKit

extension Palette {
    static let dark = Palette(
        bg: 0x0A0A0A, panel: 0x111111, lane: 0x0D0D0D, laneAlt: 0x0A0A0A,
        raised: 0x1A1A1A, field: 0x181818, ink: 0xFFFFFF, strokeAlpha: 22.0 / 255,
        hoverAlpha: 18.0 / 255, text: 0xF2F2F0, textDim: 0x9A9A96, textFaint: 0x92928E,
        onText: 0x0A0A0A, accent: 0xFF4A1C, video: 0x1E1E1E, audio: 0x151515,
        textClip: 0x1B1B1B, clipStroke: 0x2C2C2C, offline: 0x5A1F1F, hint: 0x92928E,
        well: 0x262626, control: 0x3A3A3A, button: 0x242424, buttonHover: 0x2E2E2E,
        transport: 0x161616, outline: 0x2C2C2C, meterLow: 0xD9D9D6, chip: 0xC9C9C5,
        sheet: 0x141414, sheetField: 0x1E1E1E, sheetFieldHover: 0x262626, sheetFieldStroke: 0x2E2E2E,
        sheetLabel: 0xA8A8A4, review: 0xF2C14E, focus: 0x85BFFF, accentLabel: 0xFF805F)
    static let grey = Palette(
        bg: 0x1C1C1C, panel: 0x232323, lane: 0x1F1F1F, laneAlt: 0x1C1C1C,
        raised: 0x2D2D2D, field: 0x2A2A2A, ink: 0xFFFFFF, strokeAlpha: 23.0 / 255,
        hoverAlpha: 18.0 / 255, text: 0xF2F2F0, textDim: 0xB5B5B1, textFaint: 0xA2A29E,
        onText: 0x1C1C1C, accent: 0xFF4A1C, video: 0x333333, audio: 0x2A2A2A,
        textClip: 0x303030, clipStroke: 0x444444, offline: 0x6A2A2A, hint: 0xA2A29E,
        well: 0x383838, control: 0x4C4C4C, button: 0x363636, buttonHover: 0x404040,
        transport: 0x2A2A2A, outline: 0x444444, meterLow: 0xD9D9D6, chip: 0xCFCFCB,
        sheet: 0x262626, sheetField: 0x303030, sheetFieldHover: 0x383838, sheetFieldStroke: 0x424242,
        sheetLabel: 0xAEAEAA, review: 0xF2C14E, focus: 0x85BFFF, accentLabel: 0xFF9378)
    static let amber = Palette(
        bg: 0x100B06, panel: 0x18120A, lane: 0x130E08, laneAlt: 0x100B06,
        raised: 0x261C10, field: 0x22190E, ink: 0xFFE8CC, strokeAlpha: 23.0 / 255,
        hoverAlpha: 19.0 / 255, text: 0xF7E7CF, textDim: 0xBCA584, textFaint: 0xAA9474,
        onText: 0x140E07, accent: 0xFFA43A, video: 0x2E2316, audio: 0x21180D,
        textClip: 0x2A1F13, clipStroke: 0x45341F, offline: 0x5E2414, hint: 0xAA9474,
        well: 0x352816, control: 0x523F27, button: 0x33261A, buttonHover: 0x403021,
        transport: 0x21190F, outline: 0x3E3022, meterLow: 0xE6D6BD, chip: 0xD8C6AA,
        sheet: 0x1A140C, sheetField: 0x261D13, sheetFieldHover: 0x30251A, sheetFieldStroke: 0x3A2D1F,
        sheetLabel: 0xB8A182, review: 0xF2C14E, focus: 0x85BFFF, accentLabel: 0xFFA43A)
    static let light = Palette(
        bg: 0xE3E3E0, panel: 0xF4F4F2, lane: 0xEAEAE7, laneAlt: 0xE3E3E0,
        raised: 0xFFFFFF, field: 0xFFFFFF, ink: 0x000000, strokeAlpha: 28.0 / 255,
        hoverAlpha: 14.0 / 255, text: 0x1C1C1B, textDim: 0x535350, textFaint: 0x62625F,
        onText: 0xFFFFFF, accent: 0xC9350D, video: 0x6A6A67, audio: 0x73736F,
        textClip: 0x6A6A67, clipStroke: 0x5A5A57, offline: 0x9A3A30, hint: 0x62625F,
        well: 0xD5D5D1, control: 0xC6C6C1, button: 0xE4E4E1, buttonHover: 0xDADAD6,
        transport: 0xE6E6E3, outline: 0xC4C4BF, meterLow: 0x8C8C87, chip: 0x3A3A38,
        sheet: 0xF4F4F2, sheetField: 0xFFFFFF, sheetFieldHover: 0xF8F8F6, sheetFieldStroke: 0xD3D3CE,
        sheetLabel: 0x5F5F5B, review: 0x855200, focus: 0x0058A4, accentLabel: 0xA53213)
}

enum WorkspaceTokens {
    enum Space {
        static let hairline: CGFloat = 1
        static let tight: CGFloat = 4
        static let pair: CGFloat = 6
        static let item: CGFloat = 8
        static let inset: CGFloat = 12
        static let section: CGFloat = 16
        static let page: CGFloat = 20
        static let group: CGFloat = 24
        static let action: CGFloat = 28
        static let row: CGFloat = 32
        static let rail: CGFloat = 52
    }
    enum Radius {
        static let clip: CGFloat = 4
        static let control: CGFloat = 6
        static let field: CGFloat = 8
        static let tile: CGFloat = 10
        static let card: CGFloat = 12
        static let popover: CGFloat = 14
        static let pill: CGFloat = 999
    }
    enum Media {
        static let viewer: UInt32 = 0x080808
        static let clipInk: UInt32 = 0xFFFFFF
        static let alert: UInt32 = 0xFF4A1C
        static let snap: UInt32 = 0xF2C14E
        static let video: UInt32 = 0x3A5A80
        static let audio: UInt32 = 0x2F6A47
        static let text: UInt32 = 0x664675
        static let solid: UInt32 = 0x7A6428
    }
    enum TypeSize {
        static let title: CGFloat = 24
        static let titleLine: CGFloat = 30
        static let heading: CGFloat = 15
        static let headingLine: CGFloat = 22
        static let prose: CGFloat = 15
        static let proseLine: CGFloat = 25
        static let reading: CGFloat = 14
        static let readingLine: CGFloat = 21
        static let control: CGFloat = 13
        static let controlLine: CGFloat = 18
        static let support: CGFloat = 12
        static let supportLine: CGFloat = 17
        static let time: CGFloat = 12
        static let timeLine: CGFloat = 18
        static let micro: CGFloat = 11
        static let microLine: CGFloat = 15
    }
    enum Duration {
        static let stateChange: Double = 90 / 1000.0
        static let stateExit: Double = 70 / 1000.0
        static let panel: Double = 140 / 1000.0
        static let follow: Double = 160 / 1000.0
        static let overlay: Double = 160 / 1000.0
    }
}
