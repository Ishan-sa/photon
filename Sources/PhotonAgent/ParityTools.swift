import Foundation

/// The tools added from the check of the app's commands against this table (docs/cli-parity.md).
enum ParityTools {
    static let all: [Tool] = DocSelectionTools.all       // Select menu, Magic Wand, Quick Selection, Color Range, Save Selection
        + DocChannelTools.all                            // the Channels panel
        + DocAreaTools.all                               // Layer via Copy / Cut, Fill, Stroke, Paint Bucket, Crop, Trim, merges, Auto Tone, guides, Info
        + DocContentAwareMoveTools.all                   // Patch, Content-Aware Move, Content-Aware Scale
        + [DocHueRange.tool]                             // Hue/Saturation's eyedroppers
        + [ColorSettingsTool.tool]                       // Edit ▸ Color Settings
        + DocTimelineTools.all                           // Window ▸ Timeline
        + DocVideoTimelineTools.all                      // its video timeline, Render Video
        + DocRetouchTools.all                            // healing, clone, remove, red eye; dodge, burn, sponge
        + DocTypeTools.all                               // the Type menu
        + DocFileInfoTools.all                           // File ▸ File Info
        + DocTextTools.all                               // Find and Replace Text, Check Spelling, missing fonts, Match Font
        + DocTypeStyleTools.all                          // the Character Styles, Paragraph Styles and Glyphs panels
        + DocLibraryTools.all                            // the Styles, Gradients, Patterns and Shapes panels' presets
        + DocCopyTools.all                               // Copy / Paste / Paste Into, Save As
        + PhotoParityTools.all                           // Photos: sync, crop, straighten, heal, layer order, Trash…
}
