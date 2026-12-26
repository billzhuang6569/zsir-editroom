import AppKit
import Foundation

struct MCPToolError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The tools agents get. Reading is instant; every change to the cut is played by the agent's own
/// cursor (dragging from the library, trimming edges, working the grade panel) and is one undo step.
@MainActor
enum MCPTools {
    static let instructions = """
    For interview cuts read tancut-edit-master. Call get_context. Use list_media with offset 0 to discover project sources and transcript availability even when the timeline is empty. Use search_segments with mode transcript to read continuous speech and stable word tokens in the requested scope. Use nextOffset to read more of the transcript and nextAssetOffset to read more assets. Choose each quote from speech you have read. Call present_segments with the resultSetID and ordered ranges of {first,last,reason?}, using the returned word tokens. Legacy candidateIDs selections remain supported. Use read_list to follow up on the clips your session displayed. Discovery and list presentation leave the timeline unchanged.

    For an edited draft use create_cut_draft with the original resultSetID and the current timeline slot and revision. Review or preview the plan, then apply_cut_draft only when the user asks to make the cut. That creates an editable new timeline. Reuse operationID and expectedProjectID / expectedTimelineSlot for every retry. Inspect receipt via get_context. Other timeline writes edit directly and return a receipt.

    Tan Cut：探咔 is a video editor. Times are in seconds. Video tracks are V1, V2, … (V1 is the bottom; \
    higher tracks cover lower ones) and audio tracks are A1, A2, …. A video with sound is placed as a \
    linked pair: moving, trimming or deleting either moves both. Placing, moving or trimming a clip, \
    title or solid over another on the same track overwrites what's underneath, as on the timeline. Start with \
    get_project and legacy list_media (no arguments); analyze_media finds a clip's best moments or a song's beats; \
    look_at_media shows you a clip or photo, get_media_frames returns exact source frames, and get_frame shows you the cut; search_media finds shots by what they \
    show or what's said. After looking at a clip, save what you saw with note_media; list_media gives those notes \
    back next time, so trust a clip's notes and look again only for an exact frame. Each edit is shown to the person with your own cursor and can be undone with history. \
    Use get_content or search_content with source to read the full Content inspector. select_content shows original words, format_content styles them. \
    For adding original speech use plan_content_edit then apply_content_edit only after user authorization. \
    plan_highlighted_transcript maps highlighted Feishu text to source ranges, plan_multicam_sync explains camera offsets, find_person_media reports similar faces, \
    plan_breath_cuts suggests natural pause and filler-word cuts, plan_subtitle_overlay prepares SRT/ASS/transparent-overlay handoff data, and plan_handoff preflights \
    FCP, Resolve or Premiere exchange before any export. These planning tools never change the timeline. \
    auto_edit builds a whole cut on its own, and export delivers it to a file (vertical, square or portrait too, at a \
    loudness target).
    """

    static func failure(_ message: String) -> [String: Any] {
        ["content": [["type": "text", "text": message]], "isError": true,
         "structuredContent":["status":"error","error":message,"revision":NSNull(),"warnings":[String]()] as [String:Any]]
    }

    // MARK: Definitions

    static func tool(_ name: String, _ title: String, _ description: String, _ props: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = false) -> [String: Any] {
        [
            "name": name,
            "title": title,
            "description": description,
            "inputSchema": ["type": "object", "properties": props, "required": required] as [String: Any],
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": false, "openWorldHint": false],
        ]
    }
    /// What an export with a loudness target came out at, measured from the file.
    static func loudnessJSON(_ r: LoudnessMeter.Result, target: Double?) -> [String: Any] {
        var d: [String: Any] = ["loudness_lufs": NSDecimalNumber(string: String(format: "%.1f", r.lufs)),
                                "true_peak_dbtp": NSDecimalNumber(string: String(format: "%.1f", r.truePeakDB))]
        if let target, abs(r.lufs - target) > 1 {
            d["note"] = String(format: "The target was %.0f LUFS; the sound is too quiet or too short to reach it.", target)
        }
        return d
    }

    static func num(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }

    static var definitions: [[String: Any]] {
        let editingTools: [[String:Any]] = [
            tool("get_project", "Get project", "The sequence (size, frame rate, length), tracks, and every clip with its id, track, times, source, grade, sound and transition.", readOnly: true),
            tool("import_media", "Import media", "Adds files to the library. A folder brings in everything in it (and in folders inside it) and stays linked: files added to it later come in too, and list_media gives each item's folder.", ["paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths of files or folders."]], required: ["paths"]),
            tool("download_media", "Download media", "Downloads one music or sound file you found online and adds it to the library, ready for add_clip. Give the direct link to the audio file (an .mp3, .m4a or .wav), not a web page. Only for music that's free to use; say where you found it and what its licence allows, which is noted beside the file.",
                 ["url": str("https link to the audio file itself."), "name": str("What to call it, like the track and artist."),
                  "source_page": str("The page you found it on."), "licence": str("What the licence says, for example \"Pixabay Content License: free to use, no attribution required\".")],
                 required: ["url", "source_page", "licence"]),
            tool("analyze_media", "Analyze media", "For a video or photo: its best moments, scored for focus, exposure, color, faces and steadiness. For music: tempo, beats and where bars start. Done on this Mac; cached.",
                 ["asset_id": str("A library item's id."), "moment_length": num("Length of moments to look for, in seconds (default 2).")], required: ["asset_id"], readOnly: true),
            tool("get_transcript", "Get transcript", "What's said in a video or sound file, heard on this Mac: its sentences and pauses with their times in the file (and each word's time if you ask). Use it for anything with people talking: to cut pauses, retakes and filler, keep sentences whole, find a moment by what's said, or put pictures over the talking. Made in the background after import; cached.",
                 ["asset_id": str("A library item's id."), "words": ["type": "boolean", "description": "Also every word with its start and end (default false)."]], required: ["asset_id"], readOnly: true),
            tool("look_at_media", "Look at media", "Shows you a library item: a photo, or frames from across a video in a grid, each marked with its time in the file. Use it to see what's in each shot before choosing.",
                 ["asset_id": str("A library item's id."), "frames": ["type": "integer", "description": "How many frames from across a video (default 6, at most 12)."],
                  "times": ["type": "array", "items": ["type": "number"], "description": "Or exactly which times in the file to show, in seconds (at most 12)."]],
                 required: ["asset_id"], readOnly: true),
            tool("get_media_frames", "Get media frames", "Returns separate JPEG frames from a photo or video in the media library. Use times for exact source-frame queries, or frames for an evenly spaced sample. Times are in the source file, are clamped to its duration, and at most 12 frames are returned.",
                 ["asset_id": str("A library item's id."), "frames": ["type": "integer", "description": "How many evenly spaced frames from a video (default 6, at most 12)."],
                  "times": ["type": "array", "items": ["type": "number"], "description": "Exact source times in seconds, at most 12."]],
                 required: ["asset_id"], readOnly: true),
            tool("plan_highlighted_transcript", "Plan highlighted transcript", "Reads a Feishu transcript export, matches its highlighted text to the exact word-level transcript of a media asset, and returns time ranges for a reviewable rough-cut plan. It never changes the timeline. Markdown `==highlight==`, HTML mark tags and lark-cli JSON blocks are accepted.",
                 ["asset_id": str("A library item's id."), "document": str("The Feishu document text or lark-cli JSON export."),
                  "format": str("Optional: markdown or json. Auto-detected when omitted."),
                  "padding": num("Seconds to include before and after each matched highlight, 0...2 (default 0.15).")],
                 required: ["asset_id", "document"], readOnly: true),
            tool("apply_highlighted_transcript", "Apply highlighted transcript", "Builds a reviewable rough cut from Feishu highlights after matching them to word-level source times. Matched ranges are placed in document order on the selected track, with linked audio when available. Unmatched highlights are reported and nothing is silently guessed.",
                 ["asset_id": str("A library item's id."), "document": str("The Feishu document text or lark-cli JSON export."),
                  "format": str("Optional: markdown or json. Auto-detected when omitted."),
                  "padding": num("Seconds to include before and after each matched highlight, 0...2 (default 0.15)."),
                  "start": num("Timeline start in seconds (default 0)."), "track": str("Video track such as V1 (default first unlocked video track)."),
                  "accept_ambiguous": ["type": "boolean", "description": "Required when any highlighted phrase has multiple transcript candidates. Review the returned ranges first."]],
                 required: ["asset_id", "document"]),
            tool("transcribe_doubao", "Transcribe with Doubao", "Runs the configured Doubao recording-file speech recognition task and returns sentence and word timing. The URL must be an HTTPS audio file that the API accepts. Local camera files use a separate upload bridge and are never sent as file paths.",
                 ["audio_url": str("HTTPS URL to a raw, wav, mp3 or ogg audio file that Doubao can fetch."),
                  "format": str("Optional: raw, wav, mp3 or ogg."),
                  "timeout_seconds": num("Polling timeout, 30...1800 seconds (default 600)."),
                  "asset_id": str("Optional library asset id. When provided, the returned Doubao words replace the cached transcript used by captions and planning tools.")],
                 required: ["audio_url"]),
            tool("transcribe_local_doubao", "Transcribe local media with Doubao", "Extracts a temporary 16 kHz mono WAV from a library video or audio file, uploads it through the configured user-owned HTTPS bridge, and runs Doubao's accurate recording-file recognition. The original media is never uploaded directly, changed or copied into the project. The resulting word timing is installed in the asset transcript cache.",
                 ["asset_id": str("A library video or audio item's id."),
                  "timeout_seconds": num("Polling timeout, 30...1800 seconds (default 600).")],
                 required: ["asset_id"]),
            tool("submit_doubao", "Submit Doubao transcription", "Starts a Doubao recording-file speech recognition task and returns its task id without waiting. Use poll_doubao for long recordings.",
                 ["audio_url": str("HTTPS URL to a raw, wav, mp3 or ogg audio file that Doubao can fetch."),
                  "format": str("Optional: raw, wav, mp3 or ogg."),
                  "asset_id": str("Optional library asset id to associate with this task for later cache installation.")], required: ["audio_url"]),
            tool("poll_doubao", "Poll Doubao transcription", "Checks one previously submitted Doubao task. It returns pending without blocking when recognition is not ready.",
                 ["task_id": str("Task id returned by submit_doubao."),
                  "asset_id": str("Optional library asset id. When ready, install the words into that asset's transcript cache.")], required: ["task_id"]),
            tool("plan_multicam_sync", "Plan multicam sync", "Compares the audio of two or more camera files and returns an explainable offset and confidence for each camera. It reads source audio only and does not create or change a timeline or multicam group.",
                 ["asset_ids": ["type": "array", "items": ["type": "string"], "description": "Two or more media asset ids from list_media."],
                  "reference_asset_id": str("Optional reference camera. Defaults to the first asset."),
                  "max_offset": num("Maximum offset to search in seconds, 1...60 (default 30).")],
                 required: ["asset_ids"], readOnly: true),
            tool("create_multicam_group", "Create multicam group", "Stores a reviewed multicam group with source offsets and confidence. It leaves the existing timeline untouched so the editor can place and cut the group using the native Tan Cut：探咔 interaction.",
                 ["asset_ids": ["type": "array", "items": ["type": "string"], "description": "Two or more video asset ids with camera audio from list_media."],
                  "reference_asset_id": str("Optional reference camera. Defaults to the first asset."),
                  "name": str("Optional group name."), "max_offset": num("Maximum offset to search in seconds, 1...60 (default 30)."),
                  "accept_low_confidence": ["type": "boolean", "description": "Allow low-confidence or insufficient-audio members after reviewing plan_multicam_sync."]],
                 required: ["asset_ids"]),
            tool("place_multicam_group", "Place multicam group", "Places the reviewed camera members on new video and audio tracks with their analyzed offsets. It keeps the original media linked and leaves the group metadata for later angle switching.",
                 ["group_id": str("A group id returned by create_multicam_group or get_project."),
                  "start": num("Timeline start in seconds, default 0."),
                  "accept_low_confidence": ["type": "boolean", "description": "Allow placement of members that were marked low-confidence or insufficient-audio."]],
                 required: ["group_id"]),
            tool("plan_subtitle_overlay", "Plan subtitle overlay", "Builds deterministic SRT, ASS and a transparent ProRes 4444 overlay manifest from the caption track. It uses the captions already edited in Tan Cut：探咔, does not change the timeline and does not write a render file.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Optional captioned clip ids. Leave empty for every captioned clip."],
                  "format": ["type": "string", "enum": ["srt", "ass", "manifest", "all"], "description": "Which deterministic handoff payload to return. Default all."]],
                 readOnly: true),
            tool("render_subtitle_overlay", "Render subtitle overlay", "Renders the current caption track as a transparent ProRes 4444 movie. The output is video-only with an alpha channel and never overwrites an existing file.",
                 ["path": str("Absolute destination path ending in .mov. Existing files are never overwritten."),
                  "clip_ids": ["type": "array", "items": ["type": "string"], "description": "Optional captioned clip ids. Leave empty for every captioned clip."]],
                 required: ["path"]),
            tool("find_person_media", "Find person in media", "Uses on-device Vision face-crop similarity to find likely appearances of the same visible person in other library items. Returns a review report with source times and confidence. It never writes a face database and never changes the timeline.",
                 ["reference_asset_id": str("The media item containing the person to find."),
                  "reference_time": num("Optional source time in the reference video. Defaults to the middle."),
                  "max_assets": ["type": "integer", "description": "Maximum number of other media items to scan, 1...200 (default 200)."]],
                 required: ["reference_asset_id"], readOnly: true),
            tool("plan_breath_cuts", "Plan breath cuts", "Finds natural pauses and filler words in a spoken clip and returns reviewable source and timeline ranges. It suggests overlapping alternate camera clips when available and never changes the timeline.",
                 ["clip_id": str("The spoken audio or linked video clip to inspect."),
                  "minimum_pause": num("Minimum pause in seconds, 0.25...1.5 (default 0.45)."),
                  "keep": num("Natural milliseconds kept at both ends of a pause, 0.03...0.3 seconds (default 0.1).")],
                 required: ["clip_id"], readOnly: true),
            tool("plan_handoff", "Plan NLE handoff", "Preflights the current timeline for Final Cut Pro, DaVinci Resolve or Premiere Pro and returns a deterministic loss report. It blocks only in the report and never writes an exchange file.",
                 ["profile": ["type": "string", "enum": ZsirNLEProfile.allCases.map(\.rawValue), "description": "final_cut_pro, davinci_resolve or premiere_pro."]],
                 required: ["profile"], readOnly: true),
            tool("export_handoff", "Export NLE handoff", "Writes one deterministic exchange file after the current timeline has been reviewed. It never overwrites an existing file. Run plan_handoff first and resolve blocked losses before exporting.",
                 ["profile": ["type": "string", "enum": ZsirNLEProfile.allCases.map(\.rawValue), "description": "final_cut_pro, davinci_resolve or premiere_pro."],
                  "path": str("Absolute destination path. If no extension is provided, .fcpxml, .otio or .xml is added."),
                  "accept_warnings": ["type": "boolean", "description": "Only after the user explicitly accepts the current plan_handoff warnings. Errors always block."],
                  "title": str("Optional sequence title, default project title.")], required: ["profile", "path"]),
            tool("verify_handoff", "Verify NLE handoff", "Reads an exchange file after importing it into Final Cut Pro, DaVinci Resolve or Premiere Pro. It matches stable clip IDs and checks frame boundaries, then reports what still needs visual acceptance.",
                 ["profile": ["type": "string", "enum": ZsirNLEProfile.allCases.map(\.rawValue), "description": "final_cut_pro, davinci_resolve or premiere_pro."],
                  "path": str("Absolute path to the file exported by Tan Cut：探咔 or saved by the target NLE.")], required: ["profile", "path"], readOnly: true),
            tool("note_media", "Note what's in media", "Saves what you saw in a library item after looking at it, for later edits: what happens and where (times in the file), the people, the place, the light, how steady, and its best and weakest moments. Two or three short lines. list_media hands it back as \"notes\", so it needn't be looked at again. Replaces any note it had; kept on this Mac, never in the project.",
                 ["asset_id": str("A library item's id."), "notes": str("What's in it, with times, like \"0-3s girl in a high chair eating noodles; 3-8s close-up, laughing at the camera, best moment 5s; bright kitchen, handheld but steady.\"")],
                 required: ["asset_id", "notes"]),
            tool("get_frame", "Get frame", "A picture of the cut at a time (default: the playhead), 640 pixels on its longer side.", ["time": num("Seconds.")], readOnly: true),
            tool("add_clip", "Add clip", "Drags a library item onto the timeline. A video with sound brings its audio, linked.",
                 ["asset_id": str("A library item's id."), "start": num("Where on the timeline (default: the end of the track)."),
                  "track": str("V1, V2… for video and photos; A1, A2… for audio (default V1 or A1)."),
                  "source_start": num("Where in the file to start (default 0)."), "duration": num("How long (default: the rest of the file; 5 for a photo).")],
                 required: ["asset_id"]),
            tool("add_title", "Add title", "Adds a text title, typed in.", ["text": str("The words."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there, above V1).")], required: ["text"]),
            tool("move_clip", "Move clip", "Moves a clip (and anything linked to it) in time, and optionally to another track of the same kind.", ["clip_id": str("A clip's id."), "start": num("New start."), "track": str("Optional new track.")], required: ["clip_id", "start"]),
            tool("trim_clip", "Trim clip", "Moves a clip's start and/or end edge on the timeline (and its linked clip's). The source moves with the start edge.", ["clip_id": str("A clip's id."), "start": num("New start edge."), "end": num("New end edge.")], required: ["clip_id"]),
            tool("set_speed", "Set speed", "Speeds a clip (and its linked sound) up or slows it down, keeping the same part of the file: 4 plays four times as fast and a quarter as long (a timelapse), 0.5 is slow motion. Clips after it on the track move to stay butted up.",
                 ["clip_id": str("A clip's id."), "speed": num("0.05...100; 1 is normal.")], required: ["clip_id", "speed"]),
            tool("set_speed_ramp", "Set speed ramp", "A speed ramp on a clip (and its linked sound): it plays at `around` speed, eases into `speed` for the part of the file from `from` to `to`, then eases back. For a slow-motion moment (speed 0.25, around 1), fast-normal-fast B-roll (speed 1, around 4), or ramping into a cut (`to` left out, `speed` 4: it eases up toward the clip's end). Times are seconds in the file, like source_start. The clip's length changes; clips after it on the track move to stay butted up. remove: true takes a clip's ramp away.",
                 ["clip_id": str("A clip's id."), "speed": num("The speed from `from` to `to`, 0.05...100 (1 is normal)."),
                  "from": num("Seconds in the file where it reaches `speed` (default: the clip's start, so no ease in)."),
                  "to": num("Seconds in the file where it starts easing back (default: the clip's end, so no ease out)."),
                  "ease": num("Seconds of the file each ease takes (default 0.4)."),
                  "around": num("The speed before and after (default 1)."),
                  "remove": ["type": "boolean", "description": "Take the clip's ramp away (its speed stays)."]],
                 required: ["clip_id"]),
            tool("set_captions", "Set captions", "Captions from what's said: a caption track above the video shows the words of each captioned clip in short phrases, timed to the speech, and follows every trim and move of those clips. Give clip_ids to caption those clips' speech (a video's sound is its linked audio clip); with none, every clip of people talking is captioned (sound from video files and voiceover tracks, not music). Also sets the look every caption shares (font, size, colors, shadow, where they sit, words appearing as they're said), and with edit fixes captions: a misheard word, a name spelled right, or a caption taken out. remove: true takes captions off clip_ids, or removes the caption track with none. Returns the captions.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Clips whose speech to caption (or un-caption with remove)."],
                  "remove": ["type": "boolean", "description": "Take captions off instead."],
                  "size": num("Text size, 28...400, in points for a frame 1080 pixels on its shorter side (default 64)."),
                  "position": num("Where they sit, 0.1 (top) to 0.95 (bottom) of the frame (default 0.78)."),
                  "highlight": ["type": "boolean", "description": "Light up each word as it's said (default true)."],
                  "font": str("A font family on this Mac, or \"system\" (the default)."),
                  "bold": ["type": "boolean", "description": "Bold (default true)."],
                  "tracking": num("Space between letters, as a percentage of the size, -50...100 (default 0)."),
                  "color": str("The words' color, hex (default #FFFFFF)."),
                  "highlight_color": str("The color of the word being said, hex."),
                  "outline": ["type": "boolean", "description": "A dark edge around the letters (default true)."],
                  "outline_color": str("Hex (default #000000)."),
                  "shadow": ["type": "boolean", "description": "A drop shadow, on or off (default off)."],
                  "shadow_color": str("Hex (default #000000; turns the shadow on)."),
                  "shadow_opacity": num("0...1 (default 0.6; turns the shadow on)."),
                  "shadow_blur": num("Softness, 0...60 in the size's points (default 14; turns the shadow on)."),
                  "shadow_spread": num("Shadow edge spread, -20...20 points. Negative contracts the edge, positive expands it."),
                  "shadow_distance": num("How far it falls, 0...60 in the size's points (default 5; turns the shadow on)."),
                  "shadow_angle": num("Which way it falls, degrees clockwise from straight up: 90 right, 180 down (default 180; turns the shadow on)."),
                  "align": str("left, center (default) or right."),
                  "x": num("Where they sit across the frame, 0 (left) to 1 (right): the middle of centered captions, the edge of left or right ones (default 0.5, or 0.07 for left and 0.93 for right)."),
                  "reveal": ["type": "boolean", "description": "Each word appears as it's said, instead of the whole caption at once (default false)."],
                  "hidden": ["type": "boolean", "description": "Hide or show the caption track (hidden captions aren't exported)."],
                  "edit": ["type": "array", "description": "Captions to change, each found by a timeline time inside it (as set_captions or get_project return them): the words it should say, or \"\" to take it out. The caption keeps its time.",
                           "items": ["type": "object", "properties": ["at": ["type": "number", "description": "Timeline seconds inside the caption."],
                                                                     "text": ["type": "string", "description": "What it should say."]],
                                     "required": ["at", "text"]]]]),
            tool("set_caption_splits", "Set semantic caption breaks", "Applies a complete semantic resegmentation chosen by an Agent. It changes only the breaks between recognized words. Word text, source timing, caption style and the timeline remain untouched. Read get_transcript with words=true first, then submit one boundary after each spoken source word. For Chinese, keep each row within 16 characters and avoid breaking inside a phrase.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"], "description": "Captioned audio clip ids to resegment. Empty means every captioned clip."],
                  "splits": ["type": "array", "description": "Boundary objects. Each one has a captioned clip_id and after_source, the source-time start of the word after which the new row starts.",
                             "items": ["type": "object", "properties": ["clip_id": ["type": "string"], "after_source": ["type": "number"]], "required": ["clip_id", "after_source"]]],
                  "replace": ["type": "boolean", "description": "Replace existing manual/Agent breaks on the listed clips. Default true."]], required: ["splits"]),
            tool("split_clip", "Split clip", "Cuts a clip (and its linked clip) in two with the blade. Returns the new right-hand pieces.", ["clip_id": str("A clip's id."), "at": num("Timeline time inside the clip.")], required: ["clip_id", "at"]),
            tool("delete_clips", "Delete clips", "Deletes clips and anything linked to them. With ripple, the gap closes on those clips' own tracks only; to take a stretch out of the whole film, on every track at once, use remove_range.", ["clip_ids": ["type": "array", "items": ["type": "string"]], "ripple": ["type": "boolean", "description": "Close the gap left behind on the clips' own tracks (default false)."]], required: ["clip_ids"]),
            tool("remove_range", "Remove a stretch of time", "Takes the time from start to end out of the sequence and closes the gap on every track (or only the tracks given), so everything after it moves up together and stays in sync, as Ripple Trim does. Clips crossing start or end are cut there. Locked tracks are left alone.",
                 ["start": num("Where the stretch starts, in seconds."), "end": num("Where it ends."),
                  "tracks": ["type": "array", "items": ["type": "string"], "description": "Only these tracks (V1, A1…). Default: every track."]], required: ["start", "end"]),
            tool("set_grade", "Color", "The Color effect (look, exposure, contrast, saturation, temperature, wheels) for video and photo clips; titles and solids have their own color. Leave out what shouldn't change.",
                 ["clip_ids": ["type": "array", "items": ["type": "string"]], "look": str("A look from list_looks, a .cube file path, or \"none\"."),
                  "look_intensity": num("0...1."), "exposure": num("Stops, -2...2."), "contrast": num("-50...50."), "saturation": num("-100...100."),
                  "temperature": num("-50...50, negative is cooler."), "tint": num("-50...50, positive is toward magenta."),
                  "shadows_level": num("Brightness of the darks, -100...100: lift (positive) or crush them, the rest barely moves."),
                  "midtones_level": num("Brightness of the middle tones, -100...100, like gamma."),
                  "highlights_level": num("Brightness of the brights, -100...100: pull them down (negative) or push them up."),
                  "enabled": ["type": "boolean", "description": "false switches the grade off without losing it (not shown or exported); true switches it back on."],
                  "look_expects": str("For Apple Log footage with a .cube look: \"log\" (the default once a .cube is set) gives the look the original Log image, \"rec709\" one already converted, for a LUT made for normal video.")], required: ["clip_ids"]),
            tool("list_looks", "List looks", "The built-in looks for set_grade.", readOnly: true),
            tool("set_audio", "Set level and fades", "A clip's sound level, and its fades: a sound clip's fade its sound, a video, photo, title or solid's fade its picture (in from black, out to black).", ["clip_id": str("A clip's id."), "gain_db": num("Sound level in dB, -60...12."), "fade_in": num("Seconds."), "fade_out": num("Seconds.")], required: ["clip_id"]),
            tool("set_transition", "Set transition", "A transition into a clip from the clip that ends where it starts on the same track.", ["clip_id": str("The later clip's id."), "kind": ["type": "string", "enum": ["dissolve", "dipToBlack", "wipe", "none"]], "duration": num("Seconds (default 0.5).")], required: ["clip_id", "kind"]),
            tool("add_track", "Add track", "Adds an empty track on top of the others of its kind.", ["kind": ["type": "string", "enum": ["video", "audio"]]], required: ["kind"]),
            tool("set_sequence", "Set sequence", "The frame size, frame rate and dynamic range of the cut.", ["width": ["type": "integer"], "height": ["type": "integer"], "fps": num("23.976, 24, 25, 29.97, 30, 50, 59.94, 60, 100, 119.88 or 120."),
                 "hdr": ["type": "boolean", "description": "true: HDR (HLG): HDR footage keeps its highlights in the viewer and the export (10-bit HEVC); false: SDR (Rec.709)."]]),
            tool("playback", "Playback", "Play, pause or move the playhead.", ["action": ["type": "string", "enum": ["play", "pause", "seek"]], "time": num("For seek.")], required: ["action"]),
            tool("history", "Undo or redo", "Undoes or redoes the last change (each tool call is one change).", ["action": ["type": "string", "enum": ["undo", "redo"]]], required: ["action"]),
            tool("auto_edit", "Auto edit", "Builds a whole cut from the library on its own: best moments, cut to the beat of a song if there is one, titled. Replaces what's on the timeline (one undo brings it back)."),
            tool("save_project", "Save project", "Saves the project to its file. A project that's never been saved has to be saved by the person."),
        ]
        let content = contentDefinitions.filter { definition in
            guard let name = definition["name"] as? String else { return false }
            return !InterviewTools.sharedReads.contains(name)
        }
        return (editingTools + moreDefinitions + content).map(expandStudioSchema).map(CutRoute.editSchema)
            + studioDefinitions.map(CutRoute.editSchema) + InterviewTools.definitions(external:true)
    }

    // MARK: Calls

    static func dispatchTool(_ name: String, _ args: [String: Any], model: EditorModel, client: MCPServer.Client?,
                     draft: MCPDraft? = nil, connected: () -> Bool = { true }) async throws -> [[String: Any]] {
        let target = model.cutStamp
        func stillCurrent() throws {
            try Task.checkCancellation()
            guard connected() else { throw MCPToolError("连接已关闭。") }
            try model.validateCutStamp(target)
        }
        let who = client?.name ?? "Agent"
        draft?.called(name)
        /// The project as it is now: the Magic draft's while there is one.
        func now() -> Project { draft?.project ?? model.project }
        func notInMagic() throws {
            if draft != nil { throw MCPToolError("\(name) isn't available while making a Magic edit.") }
        }
        func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return text(String(data: d, encoding: .utf8) ?? "{}")
        }
        let p = now()

        if contentNames.contains(name) {
            return json(try await contentCall(name, args, model, who, draft))
        }

        switch name {
        case "get_project":
            var reply = projectJSON(p,title:model.title,playhead:draft?.playhead ?? model.playhead)
            reply["timelineSlot"] = target.slot
            reply["timelineTitle"] = model.timelineTitle
            reply["revision"] = target.revision
            reply["poolRevision"] = target.poolRevision
            reply["events"] = model.book.events.map { ["id":$0.id.uuidString,"name":$0.name,"count":$0.members.count] as [String:Any] }
            reply["caption_tracks"] = p.captionTracks.enumerated().map { index,t in
                ["track_id":t.id.uuidString,"order":index,"name":t.name,"role":t.role.rawValue,
                 "language":t.language ?? "und","hidden":t.hidden,"locked":t.locked,"style":captionStyleJSON(t.style)] as [String:Any]
            }
            if args["use_marked_range"] as? Bool == true {
                let mark = try model.explicitSource()
                reply["marked_range"] = ["asset_id":mark.id.uuidString,"source_start":mark.from,"source_end_exclusive":mark.until,
                                         "duration":mark.length(p.fps)] as [String:Any]
            }
            return json(reply)
        case "get_captions":
            guard let track = try studioTrack(p,args:args) else { throw MCPToolError("no_captions") }
            return json(studioRows(track,p,model,args:args))
        case "get_caption_changes":
            let source = try reviewSource(args,project:p)
            let all = model.captionReviews(source:source)
            let offset = max(0,args["offset"] as? Int ?? 0),limit = min(200,max(1,args["limit"] as? Int ?? 60))
            let page = all.dropFirst(offset).prefix(limit).map { item in
                ["change_id":item.id,"batch":item.batch,"time":item.time,"before":item.before,"after":item.after,
                 "locked":item.locked,"conflict":item.conflict] as [String:Any]
            }
            return json(["count":all.count,"groups":page,"revision":target.revision,"pool_revision":target.poolRevision])
        case "caption_status":
            return json(["recognizing":model.captionRecognitionActive,"translating":model.translation.active,
                         "timelineSlot":target.slot,"revision":target.revision,"recognitionProgress":model.captionRecognitionProgress as Any? ?? NSNull(),
                         "status":model.translation.active ? model.translation.message : model.captionRecognitionMessage])

        case "list_media":
            // Labels most of the library shares ("structure", "people" in a vlog) don't tell clips apart: left out.
            let tagged = p.assets.compactMap { model.media.sceneTags($0.id) }
            var counts: [String: Int] = [:]
            for t in tagged { for name in Set(t.tags.map(\.name)) { counts[name, default: 0] += 1 } }
            let common = tagged.count >= 4 ? Set(counts.filter { Double($0.value) >= Double(tagged.count) * 0.6 }.keys) : []
            let tree = MediaTree(p)
            var assets = p.assets
            if let key = args["event_id"] as? String {
                if key == "unassigned" {
                    let assigned = Set(model.book.events.flatMap(\.members))
                    assets.removeAll { assigned.contains($0.id) }
                } else if let id = UUID(uuidString:key),let event = model.book.events.first(where:{$0.id == id}) {
                    assets.removeAll { !event.members.contains($0.id) }
                } else { throw MCPToolError("unknown_event") }
            }
            return json(assets.map { a in
                var d = assetJSON(a, media: model.media, common: common)
                // The folder it's in, for media brought in as a folder ("B-roll / Drone").
                if let at = tree.folder(of: a) { d["folder"] = tree.label(at) }
                return d
            })

        case "list_looks":
            return json(BuiltInLook.all.map(\.name))

        case "import_media":
            try notInMagic()
            let paths = args["paths"] as? [String] ?? []
            let urls = paths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            let missing = urls.filter { !FileManager.default.fileExists(atPath: $0.path) }
            guard missing.isEmpty else { throw MCPToolError("No file at " + missing.map(\.path).joined(separator: ", ")) }
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                model.importFiles(urls, offerMatch: false) { cont.resume(returning: $0) }
            }
            return json(["imported": assets.map(assetJSON), "failed": urls.count - assets.count])

        case "download_media":
            guard let link = args["url"] as? String, let url = URL(string: link.trimmingCharacters(in: .whitespaces)) else {
                throw MCPToolError("url is needed: the https link to the audio file.")
            }
            let folder = MediaDownload.folder(for: model.fileURL)
            let file: URL
            do {
                file = try await MediaDownload.fetch(url, name: args["name"] as? String, sourcePage: args["source_page"] as? String,
                                                     licence: args["licence"] as? String, into: folder)
            } catch let e as MediaDownload.Failure {
                throw MCPToolError(e.message)
            }
            try stillCurrent()
            let staged = draft == nil ? model : model.agentStaging()
            let assets: [MediaAsset] = await withCheckedContinuation { cont in
                staged.importFiles([file], offerMatch: false) { cont.resume(returning: $0) }
            }
            guard let asset = assets.first else { throw MCPToolError("Downloaded it, but couldn't add it to the library.") }
            if draft != nil { try stillCurrent() }
            draft?.addAsset(asset)
            var out = assetJSON(asset)
            out["saved_to"] = file.path
            return json(["added": out, "note": "In the library now; add it with add_clip."])

        case "analyze_media":
            let asset = try assetArg(args, p)
            if asset.kind == .audio {
                guard let m = await MediaAnalyzer.music(asset.url,audioStreamID:asset.audioStreamID) else { throw MCPToolError("Couldn't read the sound in \(asset.name).") }
                let bars = m.beats.indices.filter(m.isBarStart).map { round3(m.beats[$0]) }
                return json(["bpm": round3(m.bpm), "beat_length": round3(m.period), "beat_count": m.beats.count,
                             "first_beat": round3(m.beats.first ?? 0), "bar_starts": Array(bars.prefix(80))])
            }
            guard let a = await MediaAnalyzer.clip(asset.url, kind: asset.kind) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let length = (args["moment_length"] as? Double) ?? 2
            let score = AutoPlanner.scorer(a.samples)
            let moments = AutoPlanner.moments(a, limit: asset.duration, length: length, score: score)
            let mean = a.samples.map(\.luma).reduce(0, +) / Double(max(1, a.samples.count))
            var out: [String: Any] = [
                "duration": round3(min(a.duration, asset.duration)),
                "best_moments": moments.map { ["start": round3($0.start), "end": round3($0.end), "score": round3($0.score), "faces": $0.faces] },
                "average_brightness": round3(mean),
                "has_faces": a.samples.contains { $0.faces > 0 },
            ]
            if let created = a.created { out["filmed"] = ISO8601DateFormatter().string(from: created) }
            if a.samples.contains(where: { $0.utility == true }) { out["looks_like_a_screenshot_or_document"] = true }
            return json(out)

        case "get_transcript":
            let asset = try assetArg(args, p)
            guard asset.kind != .image, let url = model.media.soundURL(asset.id,audioStreamID:asset.audioStreamID) else {
                return json(["asset_id": asset.id.uuidString, "status": "no_sound", "note": "\(asset.name) has no sound."])
            }
            guard Transcripts.available else {
                return json(["asset_id": asset.id.uuidString, "status": "unavailable", "note": "Hearing speech needs macOS 26 on this Mac."])
            }
            guard let t = await Transcripts.shared.ready(url,audioStreamID:asset.audioStreamID) else {
                if Transcripts.shared.state(for:url,audioStreamID:asset.audioStreamID) == .unsupported, let language = Transcripts.shared.unsupportedLanguage {
                    return json(["asset_id": asset.id.uuidString, "status": "unsupported_language",
                                 "note": "\(language) speech can't be transcribed on this Mac (Apple's on-device speech recognition doesn't have it). The person can choose the speech language in Tan Cut：探咔's Settings › General."])
                }
                return json(["asset_id": asset.id.uuidString, "status": "failed", "note": "Couldn't hear what's said in \(asset.name)."])
            }
            return json(transcriptJSON(t, asset: asset, words: args["words"] as? Bool ?? false))

        case "look_at_media":
            let asset = try assetArg(args, p)
            guard asset.kind != .audio else { throw MCPToolError("\(asset.name) is sound only; analyze_media finds its beats.") }
            let frames = (args["frames"] as? Int) ?? 6
            let times = (args["times"] as? [Any])?.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            guard let sheet = await ContactSheet.make(asset, frames: frames, around: times) else { throw MCPToolError("Couldn't look at \(asset.name).") }
            let note = asset.kind == .image ? "\(asset.name), a photo." :
                "\(asset.name), \(round3(asset.duration))s long. Frames at " + sheet.times.map { String(format: "%.1fs", $0) }.joined(separator: ", ") + ", left to right, top to bottom."
            let saved = MediaNotes.note(for: asset.path).map { " Its saved notes: \($0.text) Update them with note_media if you see more." }
                ?? " Save what you see with note_media."
            return [["type": "image", "data": sheet.jpeg.base64EncodedString(), "mimeType": "image/jpeg"], ["type": "text", "text": note + saved]]

        case "get_media_frames":
            let asset = try assetArg(args, p)
            guard asset.kind != .audio else { throw MCPToolError("\(asset.name) is sound only; analyze_media finds its beats.") }
            let frames = (args["frames"] as? Int) ?? FrameRequest.defaultCount
            let times = (args["times"] as? [Any])?.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
            guard let images = await MediaFrames.make(asset, frames: frames, at: times) else {
                throw MCPToolError("Couldn't read frames from \(asset.name).")
            }
            var content: [[String: Any]] = images.map {
                ["type": "image", "data": $0.jpeg.base64EncodedString(), "mimeType": "image/jpeg"]
            }
            let metadata: [[String: Any]] = images.enumerated().map { index, frame in
                ["index": index, "source_time": frame.sourceTime.map(round3) ?? NSNull()]
            }
            content.append(["type": "text", "text": String(data: (try? JSONSerialization.data(
                withJSONObject: ["asset_id": asset.id.uuidString, "name": asset.name, "frames": metadata],
                options: [.prettyPrinted, .sortedKeys])) ?? Data(), encoding: .utf8) ?? "{}"])
            return content

        case "plan_highlighted_transcript":
            let asset = try assetArg(args, p)
            guard asset.kind != .image, let url = model.media.soundURL(asset.id,audioStreamID:asset.audioStreamID) else {
                return json(["asset_id": asset.id.uuidString, "status": "no_sound",
                             "note": "\(asset.name) has no speech track to match."])
            }
            guard let document = args["document"] as? String, !document.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("Give the Feishu document text or lark-cli JSON export in document.")
            }
            guard Transcripts.available else {
                return json(["asset_id": asset.id.uuidString, "status": "unavailable",
                             "note": "Speech matching needs macOS 26 on this Mac."])
            }
            guard let transcript = await Transcripts.shared.ready(url,audioStreamID:asset.audioStreamID) else {
                let status = Transcripts.shared.state(for:url,audioStreamID:asset.audioStreamID) == .unsupported ? "unsupported_language" : "failed"
                return json(["asset_id": asset.id.uuidString, "status": status,
                             "note": "Couldn't read the word-level transcript for \(asset.name)."])
            }
            let highlights = FeishuHighlightParser.parse(document, format: args["format"] as? String)
            guard !highlights.isEmpty else {
                throw MCPToolError("No highlighted text was found. Use ==highlight==, <mark>highlight</mark>, or highlighted lark-cli JSON blocks.")
            }
            let words = transcript.words.map { FeishuTranscriptWord(start: $0.start, end: $0.end, text: $0.text) }
            let plan = FeishuHighlightMatcher.match(highlights, words: words)
            let padding = min(2, max(0, (args["padding"] as? Double) ?? 0.15))
            let ranges = plan.matches.map { match in
                let start = max(0, match.start - padding)
                let end = max(start, min(max(start, asset.duration), match.end + padding))
                return ["highlight_index": match.highlight.index, "text": match.highlight.text,
                 "start": round3(start), "end": round3(end),
                 "matched_start": round3(match.start), "matched_end": round3(match.end),
                 "confidence": round3(match.confidence), "candidate_count": match.candidateCount,
                 "context": match.context, "feishu_color": match.highlight.color ?? NSNull(),
                 "feishu_comment": match.highlight.comment ?? NSNull()] as [String: Any]
            }.sorted { (left: [String: Any], right: [String: Any]) in
                (left["start"] as? Double ?? 0) < (right["start"] as? Double ?? 0)
            }
            let status = plan.matches.isEmpty ? "unmatched" : (plan.unmatched.isEmpty ? "matched" : "partial")
            return json(["asset_id": asset.id.uuidString, "name": asset.name, "status": status,
                         "highlights": highlights.count, "matched": plan.matches.count,
                         "unmatched": plan.unmatched.map { ["index": $0.index, "text": $0.text] as [String: Any] },
                         "cut_ranges": ranges, "note": "These are source-file seconds. Review the ranges before using timeline edit tools."])

        case "apply_highlighted_transcript":
            let asset = try assetArg(args, p)
            guard asset.kind == .video else { throw MCPToolError("The highlighted rough cut needs a video asset.") }
            guard let document = args["document"] as? String, !document.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("Give the Feishu document text or lark-cli JSON export in document.")
            }
            guard Transcripts.available else { throw MCPToolError("Speech matching needs macOS 26 on this Mac.") }
            guard let transcriptURL = model.media.soundURL(asset.id,audioStreamID:asset.audioStreamID),
                  let transcript = await Transcripts.shared.ready(transcriptURL,audioStreamID:asset.audioStreamID) else {
                throw MCPToolError("Couldn't read the word-level transcript for \(asset.name).")
            }
            let highlights = FeishuHighlightParser.parse(document, format: args["format"] as? String)
            guard !highlights.isEmpty else { throw MCPToolError("No highlighted text was found.") }
            let plan = FeishuHighlightMatcher.match(highlights,
                                                    words: transcript.words.map { FeishuTranscriptWord(start: $0.start, end: $0.end, text: $0.text) })
            guard !plan.matches.isEmpty else { throw MCPToolError("None of the highlights matched the transcript.") }
            if plan.matches.contains(where: { $0.candidateCount > 1 }), args["accept_ambiguous"] as? Bool != true {
                throw MCPToolError("Some highlights have multiple transcript candidates. Review plan_highlighted_transcript, then call again with accept_ambiguous=true if those ranges are correct.")
            }
            let padding = min(2, max(0, double(args["padding"]) ?? 0.15))
            let videoTrack: UUID
            if let track = args["track"] as? String {
                videoTrack = try trackArg(track, p, kind: .video)
            } else {
                guard let free = p.videoTracks.first(where: { !$0.locked }) else { throw MCPToolError("Every video track is locked.") }
                videoTrack = free.id
            }
            let audioTrack = p.audioTracks.first(where: { !$0.locked })?.id
            var cursor = p.snapFrame(max(0, double(args["start"]) ?? 0))
            var clips: [Clip] = []
            var previousSourceEnd = -Double.infinity
            for match in plan.matches.sorted(by: { $0.highlight.index < $1.highlight.index }) {
                // Keep document order even when the review padding makes neighbouring highlights touch.
                // A repeated range still fails instead of silently placing the same source twice.
                let requestedStart = p.snapFrame(max(0, match.start - padding))
                let sourceStart = p.snapFrame(max(requestedStart, previousSourceEnd))
                let sourceEnd = p.snapFrame(min(asset.duration, match.end + padding))
                guard sourceEnd > sourceStart else {
                    throw MCPToolError("Highlights overlap or repeat the same source range. Review the plan before applying it.")
                }
                previousSourceEnd = sourceEnd
                let duration = max(1 / p.fps, p.snapFrame(sourceEnd - sourceStart))
                let linkID = asset.hasAudio ? UUID() : nil
                var video = Clip(trackID: videoTrack, kind: .video, assetID: asset.id,
                                 start: cursor, duration: duration, sourceStart: sourceStart)
                video.linkID = linkID
                clips.append(video)
                if asset.hasAudio, let audioTrack {
                    var audio = Clip(trackID: audioTrack, kind: .audio, assetID: asset.id, audioStreamID:asset.audioStreamID,
                                     start: cursor, duration: duration, sourceStart: sourceStart)
                    audio.linkID = linkID
                    clips.append(audio)
                }
                cursor += duration
            }
            try await perform([.place(model.withSourceCaptions(clips,in:p), asset: asset.id)], model, who, draft)
            return json(["status": "applied", "asset_id": asset.id.uuidString,
                         "matched": plan.matches.count, "unmatched": plan.unmatched.map { ["index": $0.index, "text": $0.text] as [String: Any] },
                         "clip_ids": clips.map(\.id.uuidString), "start": round3(clips.map(\.start).min() ?? 0),
                         "end": round3(clips.map(\.end).max() ?? 0),
                         "note": "The rough cut follows highlight order. Review the placed ranges, especially low-confidence matches, before continuing the edit."])

        case "transcribe_doubao":
            guard let rawURL = args["audio_url"] as? String,
                  let audioURL = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                  audioURL.scheme?.lowercased() == "https" else {
                throw MCPToolError("audio_url must be an HTTPS URL that Doubao can fetch.")
            }
            guard let apiKey = doubaoAPIKeyStore.read(), !apiKey.isEmpty else {
                throw MCPToolError("Configure the Doubao speech API key in Settings > Transcription first.")
            }
            let timeoutSeconds = min(1_800, max(30, Int(double(args["timeout_seconds"]) ?? 600)))
            let client = DoubaoASRClient(configuration: DoubaoASRConfiguration(apiKey: apiKey))
            do {
                let transcript = try await client.recognize(publicAudioURL: audioURL,
                                                             format: args["format"] as? String,
                                                             timeout: .seconds(Int64(timeoutSeconds)))
                if let assetID = (args["asset_id"] as? String).flatMap(UUID.init(uuidString:)),
                   let localURL = model.media.soundURL(assetID,audioStreamID:p.asset(assetID)?.audioStreamID) {
                    let native = Transcript(words: transcript.words.map { .init(start: $0.start, end: $0.end, text: $0.text) },
                                             language: transcript.language ?? "zh-CN")
                    try stillCurrent()
                    Transcripts.shared.install(native, for:localURL,audioStreamID:p.asset(assetID)?.audioStreamID)
                }
                return json(["status": "ready", "text": transcript.text,
                             "language": transcript.language.map { $0 as Any } ?? (NSNull() as Any),
                             "utterances": transcript.utterances.map { utterance in
                                 ["start": round3(utterance.start), "end": round3(utterance.end),
                                  "text": utterance.text, "speaker": utterance.speaker ?? NSNull(),
                                  "words": utterance.words.map { word in
                                      ["start": round3(word.start), "end": round3(word.end),
                                       "text": word.text, "confidence": word.confidence ?? NSNull(),
                                       "speaker": word.speaker ?? NSNull()] as [String: Any]
                                  }] as [String: Any]
                             },
                             "words": transcript.words.map { word in
                                 ["start": round3(word.start), "end": round3(word.end),
                                  "text": word.text, "confidence": word.confidence ?? NSNull(),
                                  "speaker": word.speaker ?? NSNull()] as [String: Any]
                             }, "raw_status": transcript.rawStatus ?? NSNull()])
            } catch {
                throw MCPToolError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }

        case "transcribe_local_doubao":
            let asset = try assetArg(args, p)
            guard asset.kind != .image, asset.hasAudio else {
                throw MCPToolError("Choose a video or audio asset with an audio track.")
            }
            guard let apiKey = doubaoAPIKeyStore.read(), !apiKey.isEmpty else {
                throw MCPToolError("Configure the Doubao speech API key in Settings > Transcription first.")
            }
            guard let endpoint = DoubaoUploadSettings.endpoint else {
                throw MCPToolError(DoubaoUploadError.missingEndpoint.localizedDescription)
            }
            let timeoutSeconds = min(1_800, max(30, Int(double(args["timeout_seconds"]) ?? 600)))
            do {
                let transcript = try await DoubaoLocalAudioPreparer.withWorkspace { folder in
                    let prepared = try await DoubaoLocalAudioPreparer.prepare(assetURL:asset.url,audioStreamID:asset.audioStreamID,in:folder)
                    try Task.checkCancellation()
                    try stillCurrent()
                    let bridge = try DoubaoHTTPSUploadBridge(endpoint:endpoint,
                                                             token:doubaoUploadTokenStore.read(),
                                                             responseURLKeyPath:DoubaoUploadSettings.responseURLKeyPath)
                    let client = DoubaoASRClient(configuration:DoubaoASRConfiguration(apiKey:apiKey))
                    return try await client.recognize(localAudioURL:prepared,via:bridge,
                                                      format:"wav",timeout:.seconds(Int64(timeoutSeconds)))
                }
                let native = transcript.nativeTranscript
                guard !native.words.isEmpty else { throw MCPToolError("No timed speech. Previous transcript unchanged.") }
                try stillCurrent()
                Transcripts.shared.install(native, for: model.media.soundURL(asset.id,audioStreamID:asset.audioStreamID) ?? asset.url,audioStreamID:asset.audioStreamID)
                return json(["status": "ready", "asset_id": asset.id.uuidString, "text": transcript.text,
                             "language": transcript.language.map { $0 as Any } ?? (NSNull() as Any),
                             "utterances": transcript.utterances.map { utterance in
                                 ["start": round3(utterance.start), "end": round3(utterance.end),
                                  "text": utterance.text, "speaker": utterance.speaker.map { $0 as Any } ?? (NSNull() as Any)] as [String: Any]
                             }, "words": transcript.words.map { word in
                                 ["start": round3(word.start), "end": round3(word.end), "text": word.text,
                                  "confidence": word.confidence ?? NSNull(), "speaker": word.speaker ?? NSNull()] as [String: Any]
                             }, "upload": "user_owned_https_bridge", "original_media_unchanged": true])
            } catch {
                throw MCPToolError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }

        case "submit_doubao":
            guard let rawURL = args["audio_url"] as? String,
                  let audioURL = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
                  audioURL.scheme?.lowercased() == "https" else {
                throw MCPToolError("audio_url must be an HTTPS URL that Doubao can fetch.")
            }
            guard let apiKey = doubaoAPIKeyStore.read(), !apiKey.isEmpty else {
                throw MCPToolError("Configure the Doubao speech API key in Settings > Transcription first.")
            }
            do {
                let client = DoubaoASRClient(configuration: DoubaoASRConfiguration(apiKey: apiKey))
                let taskID = try await client.submit(publicAudioURL: audioURL, format: args["format"] as? String)
                try stillCurrent()
                if let assetID = args["asset_id"] as? String {
                    guard let id = UUID(uuidString: assetID), p.asset(id) != nil else {
                        throw MCPToolError("asset_id must refer to an asset in this project.")
                    }
                    UserDefaults.standard.set(id.uuidString, forKey: "zsir.doubao.task.asset.\(taskID)")
                }
                return json(["status": "submitted", "task_id": taskID, "note": "Poll with poll_doubao. The task id is safe to retain in the current Agent session."])
            } catch {
                throw MCPToolError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }

        case "poll_doubao":
            guard let taskID = args["task_id"] as? String, !taskID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("task_id is required.")
            }
            guard let apiKey = doubaoAPIKeyStore.read(), !apiKey.isEmpty else {
                throw MCPToolError("Configure the Doubao speech API key in Settings > Transcription first.")
            }
            do {
                let client = DoubaoASRClient(configuration: DoubaoASRConfiguration(apiKey: apiKey))
                guard let transcript = try await client.poll(taskID: taskID) else {
                    return json(["status": "pending", "task_id": taskID])
                }
                let storedAssetID = (args["asset_id"] as? String) ?? UserDefaults.standard.string(forKey: "zsir.doubao.task.asset.\(taskID)")
                if let assetID = storedAssetID.flatMap(UUID.init(uuidString:)),
                   let localURL = model.media.soundURL(assetID,audioStreamID:p.asset(assetID)?.audioStreamID) {
                    let native = Transcript(words: transcript.words.map { .init(start: $0.start, end: $0.end, text: $0.text) },
                                             language: transcript.language ?? "zh-CN")
                    try stillCurrent()
                    Transcripts.shared.install(native, for:localURL,audioStreamID:p.asset(assetID)?.audioStreamID)
                }
                UserDefaults.standard.removeObject(forKey: "zsir.doubao.task.asset.\(taskID)")
                return json(["status": "ready", "task_id": taskID, "text": transcript.text,
                             "language": transcript.language.map { $0 as Any } ?? (NSNull() as Any),
                             "utterances": transcript.utterances.map { utterance in
                                 ["start": round3(utterance.start), "end": round3(utterance.end), "text": utterance.text,
                                  "speaker": utterance.speaker ?? NSNull()] as [String: Any]
                             }, "words": transcript.words.map { word in
                                 ["start": round3(word.start), "end": round3(word.end), "text": word.text,
                                  "confidence": word.confidence ?? NSNull(), "speaker": word.speaker ?? NSNull()] as [String: Any]
                             }])
            } catch {
                throw MCPToolError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }

        case "plan_multicam_sync":
            let rawIDs = args["asset_ids"] as? [String] ?? []
            let ids = rawIDs.compactMap(UUID.init(uuidString:))
            guard ids.count >= 2 else { throw MCPToolError("Give at least two asset ids from list_media.") }
            guard ids.count == rawIDs.count else {
                throw MCPToolError("asset_ids must be ids from list_media.")
            }
            guard Set(ids).count == ids.count else { throw MCPToolError("asset_ids contains a duplicate.") }
            let assetsByID = Dictionary(uniqueKeysWithValues: p.assets.map { ($0.id, $0) })
            let assets = ids.compactMap { assetsByID[$0] }
            guard assets.count == ids.count else { throw MCPToolError("One or more asset ids aren't in this project.") }
            guard assets.filter({ $0.kind != .image }).count >= 2 else {
                throw MCPToolError("Give at least two video or audio assets with sound.")
            }
            let referenceID = (args["reference_asset_id"] as? String).flatMap(UUID.init(uuidString:)) ?? ids[0]
            guard ids.contains(referenceID), let reference = assets.first(where: { $0.id == referenceID }) else {
                throw MCPToolError("reference_asset_id must be one of asset_ids.")
            }
            guard reference.kind == .audio || (reference.kind == .video && reference.hasAudio) else {
                throw MCPToolError("The reference asset must contain audio.")
            }
            let maximumOffset = min(60, max(1, (args["max_offset"] as? Double) ?? 30))
            guard let plan = await MulticamSyncRuntime.fromAssets(reference: reference, others: assets, maximumOffset: maximumOffset) else {
                throw MCPToolError("Couldn't read audio from the camera files.")
            }
            if plan.entries.contains(where: { $0.status != "matched" && $0.status != "reference" }), args["accept_low_confidence"] as? Bool != true {
                throw MCPToolError("Some camera audio could not be matched reliably. Review plan_multicam_sync, then call again with accept_low_confidence=true only for members you accept.")
            }
            let byID = Dictionary(uniqueKeysWithValues: assets.map { ($0.id, $0.name) })
            return json(["reference_asset_id": plan.referenceID.uuidString, "resolution_seconds": round3(1 / plan.envelopeRate),
                         "entries": plan.entries.map { ["asset_id": $0.assetID.uuidString, "name": byID[$0.assetID] ?? "",
                                                         "offset_seconds": round3($0.offsetSeconds), "score": round3($0.score),
                                                         "status": $0.status] as [String: Any] },
                         "note": "reference_time = asset_time + offset_seconds. Negative offsets mean a camera began earlier. Review low-confidence entries before creating a multicam group, then shift the whole group so its earliest start is zero."])

        case "create_multicam_group":
            let rawIDs = args["asset_ids"] as? [String] ?? []
            let ids = rawIDs.compactMap(UUID.init(uuidString:))
            guard ids.count >= 2, ids.count == rawIDs.count, Set(ids).count == ids.count else {
                throw MCPToolError("asset_ids must contain at least two distinct ids from list_media.")
            }
            let assetsByID = Dictionary(uniqueKeysWithValues: p.assets.map { ($0.id, $0) })
            let assets = ids.compactMap { assetsByID[$0] }
            guard assets.count == ids.count, assets.allSatisfy({ $0.kind == .video && $0.hasAudio }) else {
                throw MCPToolError("Every multicam member must be a video asset with audio.")
            }
            let referenceID = (args["reference_asset_id"] as? String).flatMap(UUID.init(uuidString:)) ?? ids[0]
            guard ids.contains(referenceID), let reference = assets.first(where: { $0.id == referenceID }) else {
                throw MCPToolError("reference_asset_id must be one of asset_ids.")
            }
            let maximumOffset = min(60, max(1, double(args["max_offset"]) ?? 30))
            guard let plan = await MulticamSyncRuntime.fromAssets(reference: reference, others: assets, maximumOffset: maximumOffset) else {
                throw MCPToolError("Couldn't read audio from the camera files.")
            }
            let providedName = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let groupName = providedName.flatMap { $0.isEmpty ? nil : $0 } ?? "Multicam \((p.multicamGroups?.count ?? 0) + 1)"
            let group = MulticamGroup(id: UUID(), name: groupName,
                                     referenceAssetID: plan.referenceID,
                                     members: plan.entries.map { .init(assetID: $0.assetID,
                                                                        offsetMilliseconds: Int64(($0.offsetSeconds * 1_000).rounded()),
                                                                        confidence: $0.score, status: $0.status) })
            try await perform([.change(nil, "Create multicam group") { project in
                project.multicamGroups = (project.multicamGroups ?? []) + [group]
            }], model, who, draft)
            return json(["status": "created", "group_id": group.id.uuidString, "name": group.name,
                         "reference_asset_id": group.referenceAssetID.uuidString,
                         "members": group.members.map { ["asset_id": $0.assetID.uuidString,
                                                            "offset_ms": $0.offsetMilliseconds,
                                                            "confidence": round3($0.confidence), "status": $0.status] as [String: Any] },
                         "note": "The group metadata is saved and the existing timeline is untouched. Place the camera files or use the native multicam UI after reviewing low-confidence members."])

        case "place_multicam_group":
            guard let groupString = args["group_id"] as? String,
                  let groupID = UUID(uuidString: groupString),
                  let group = p.multicamGroups?.first(where: { $0.id == groupID }) else {
                throw MCPToolError("No multicam group with that group_id. Call get_project after create_multicam_group.")
            }
            let start = p.snapFrame(max(0, double(args["start"]) ?? 0))
            if group.members.contains(where: { $0.status != "matched" && $0.status != "reference" }), args["accept_low_confidence"] as? Bool != true {
                throw MCPToolError("This group contains low-confidence members. Review it before placing, or pass accept_low_confidence=true.")
            }
            let minimumOffset = group.members.map(\.offsetMilliseconds).min() ?? 0
            let offsetBase = max(0, -minimumOffset)
            let videoTracks = group.members.map { _ in UUID() }
            let audioTracks = group.members.map { _ in UUID() }
            var newTracks: [Track] = videoTracks.map { id in var track = Track(kind: .video); track.id = id; return track }
                + audioTracks.map { id in var track = Track(kind: .audio); track.id = id; return track }
            let members = group.members.enumerated().compactMap { index, member -> (Clip, Clip)? in
                guard let asset = p.asset(member.assetID), asset.kind == .video, asset.hasAudio else { return nil }
                let clipStart = p.snapFrame(start + Double(member.offsetMilliseconds + offsetBase) / 1_000)
                let linkID = UUID()
                var video = Clip(trackID: videoTracks[index], kind: .video, assetID: member.assetID,
                                 start: clipStart, duration: asset.duration)
                video.linkID = linkID
                var audio = Clip(trackID: audioTracks[index], kind: .audio, assetID: member.assetID, audioStreamID:asset.audioStreamID,
                                 start: clipStart, duration: asset.duration)
                audio.linkID = linkID
                return (video, audio)
            }
            guard members.count == group.members.count else { throw MCPToolError("One or more group members are offline or no longer video with audio.") }
            let clips = members.flatMap { [$0.0, $0.1] }
            try await perform([
                .change(nil, "Add multicam tracks") { project in
                    project.videoTracks.append(contentsOf: newTracks.filter { $0.kind == .video })
                    project.audioTracks.append(contentsOf: newTracks.filter { $0.kind == .audio })
                },
                .place(clips, asset: nil)
            ], model, who, draft)
            return json(["status": "placed", "group_id": group.id.uuidString, "start": round3(start),
                         "clip_ids": clips.map(\.id.uuidString), "video_tracks": videoTracks.map(\.uuidString),
                         "audio_tracks": audioTracks.map(\.uuidString),
                         "note": "Camera members were placed on separate linked tracks. The group metadata remains available for a future angle-switching surface."])

        case "plan_subtitle_overlay":
            guard !p.captionTracks.isEmpty else { return json(["status":"no_captions"]) }
            let format = (args["format"] as? String)?.lowercased() ?? "all"
            guard ["all","srt","ass","manifest"].contains(format) else { throw MCPToolError("format is all, srt, ass or manifest.") }
            let pack = try CaptionDelivery.requested(args,project:p,model:model)
            let first = pack.lanes[0].manifest
            var result:[String:Any] = ["status":"planned","cue_count":pack.count,"track_count":pack.lanes.count,"losses":pack.package.losses,
                                       "codec":first.codec,"pixel_format":first.pixelFormat,"transparent":true,"audio":false]
            if format == "all" || format == "srt" {
                result["srt_tracks"] = pack.lanes.map { ["track_id":$0.track.id.uuidString,"name":$0.label+".srt","srt":ZsirSubtitleExport.srt($0.manifest.cues)] }
                if pack.lanes.count == 1 { result["srt"] = ZsirSubtitleExport.srt(first.cues) }
            }
            if format == "all" || format == "ass" { result["ass"] = pack.ass() }
            if format == "all" || format == "manifest" {
                let data = try pack.lanes.count == 1 ? ZsirSubtitleExport.manifestData(first) : pack.json()
                result["manifest"] = String(decoding:data,as:UTF8.self)
            }
            return json(result)

        case "render_subtitle_overlay":
            try notInMagic()
            guard let path = args["path"] as? String else { throw MCPToolError("path is required.") }
            let expandedPath = (path as NSString).expandingTildeInPath
            guard expandedPath.hasPrefix("/") else { throw MCPToolError("path must be an absolute local path.") }
            let output = URL(fileURLWithPath: expandedPath)
            guard output.isFileURL else { throw MCPToolError("path must be an absolute local path.") }
            guard output.pathExtension.lowercased() == "mov" else { throw MCPToolError("Subtitle overlay output must end in .mov.") }
            guard !p.captionTracks.isEmpty else { return json(["status":"no_captions"]) }
            let pack = try CaptionDelivery.requested(args,project:p,model:model)
            let report: ZsirSubtitleRenderReport
            do {
                report = try await pack.render(to:output)
            } catch {
                throw MCPToolError(error.localizedDescription)
            }
            return json(["status": "rendered", "report": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(report))) ?? [:],
                         "note": "The transparent ProRes 4444 movie is ready for import into Final Cut Pro, DaVinci Resolve or Premiere Pro. It is video-only and has not replaced any source media."])

        case "find_person_media":
            let reference = try assetArg(args, p)
            guard reference.kind != .audio else { throw MCPToolError("The reference item needs a picture with a visible person.") }
            let referenceTime = double(args["reference_time"])
            let maximumAssets = min(200, max(1, Int(double(args["max_assets"]) ?? 200)))
            guard let matches = await PersonSearch.find(reference: reference, referenceTime: referenceTime,
                                                        candidates: p.assets, maximumAssets: maximumAssets) else {
                return json(["status": "no_reference_face", "reference_asset_id": reference.id.uuidString,
                             "note": "No sufficiently visible face was found at the reference frame. Give reference_time for a clearer frame."])
            }
            let names = Dictionary(uniqueKeysWithValues: p.assets.map { ($0.id, $0.name) })
            let results = matches.map { match in
                ["asset_id": match.assetID.uuidString, "name": names[match.assetID] ?? "",
                 "times": match.times.map(round3), "confidence": round3(match.confidence),
                 "distance": round3(Double(match.distance)), "faces_sampled": match.faceCount] as [String: Any]
            }
            return json(["status": results.isEmpty ? "no_match" : "matched",
                         "reference_asset_id": reference.id.uuidString, "matches": results,
                         "note": "On-device face-crop similarity is a review aid, not identity verification. Confirm representative frames before putting a result on the timeline."])

        case "plan_breath_cuts":
            guard let clipID = (args["clip_id"] as? String).flatMap(UUID.init(uuidString:)), let clip = p.clip(clipID) else {
                throw MCPToolError("No clip with that clip_id. get_project has the clip ids.")
            }
            guard let assetID = clip.assetID, let asset = p.asset(assetID), asset.kind != .image,
                  let transcript = model.media.transcript(assetID,audioStreamID:p.asset(assetID)?.audioStreamID), !transcript.isEmpty else {
                throw MCPToolError("That clip has no cached transcript. Import or transcribe its sound first.")
            }
            guard !clip.isReversed, clip.ramp == nil, clip.speed > 0 else {
                return json(["status": "unsupported_mapping", "clip_id": clip.id.uuidString,
                             "note": "Breath-cut mapping currently needs a forward clip with constant positive speed. Review reversed, frozen or speed-ramped clips manually in the native timeline."])
            }
            let minimumPause = Int64((min(1.5, max(0.25, double(args["minimum_pause"]) ?? 0.45)) * 1_000).rounded())
            let keep = Int64((min(0.3, max(0.03, double(args["keep"]) ?? 0.1)) * 1_000).rounded())
            let words = transcript.words.map { ZsirSpeechWord(startMilliseconds: Int64(($0.start * 1_000).rounded()),
                                                               endMilliseconds: Int64(($0.end * 1_000).rounded()), text: $0.text) }
            let sourceStartMilliseconds = Int64((clip.sourceStart * 1_000).rounded())
            let sourceEndMilliseconds = min(Int64((asset.duration * 1_000).rounded()),
                                            sourceStartMilliseconds + Int64((clip.duration * clip.speed * 1_000).rounded()))
            let candidates = ZsirBreathCutPlanner.candidates(words: words, durationMilliseconds: Int64((asset.duration * 1_000).rounded()),
                                                             minimumPauseMilliseconds: minimumPause, keepMilliseconds: keep)
                .compactMap { candidate -> ZsirBreathCut? in
                    let start = max(candidate.startMilliseconds, sourceStartMilliseconds)
                    let end = min(candidate.endMilliseconds, sourceEndMilliseconds)
                    guard end > start else { return nil }
                    return ZsirBreathCut(startMilliseconds: start, endMilliseconds: end, kind: candidate.kind,
                                         reason: candidate.reason, confidence: candidate.confidence)
                }
            let videoClip = clip.kind == .video ? clip : p.clips.first { $0.linkID == clip.linkID && $0.kind == .video }
            let names = Dictionary(uniqueKeysWithValues: p.clips.map { ($0.id, p.name(of: $0)) })
            let suggestions = candidates.map { candidate -> [String: Any] in
                let sourceStart = Double(candidate.startMilliseconds) / 1_000
                let sourceEnd = Double(candidate.endMilliseconds) / 1_000
                let timelineStart = max(clip.start, min(clip.end, clip.start + (sourceStart - clip.sourceStart) / clip.speed))
                let timelineEnd = max(timelineStart, min(clip.end, clip.start + (sourceEnd - clip.sourceStart) / clip.speed))
                let alternates = p.clips.filter { other in
                    other.kind == .video && other.id != videoClip?.id && other.start < timelineEnd && other.end > timelineStart
                        && other.assetID != clip.assetID
                }.prefix(6).map { ["clip_id": $0.id.uuidString, "name": names[$0.id] ?? "",
                                    "track": trackName($0.trackID, p), "start": round3($0.start), "end": round3($0.end)] as [String: Any] }
                return ["kind": candidate.kind, "reason": candidate.reason,
                        "confidence": round3(candidate.confidence), "source_start": round3(sourceStart),
                        "source_end": round3(sourceEnd), "timeline_start": round3(timelineStart),
                        "timeline_end": round3(timelineEnd), "angle_candidates": Array(alternates),
                        "risk": alternates.isEmpty ? "jump_cut_review" : "cut_to_angle_review"]
            }
            return json(["status": "planned", "clip_id": clip.id.uuidString, "asset_id": asset.id.uuidString,
                         "candidates": suggestions,
                         "note": "These are reviewable suggestions. Keep a natural tail and head around each breath. Use an angle candidate when available, then approve each remove_range or trim before changing the timeline."])

        case "plan_handoff":
            guard let rawProfile = args["profile"] as? String, let profile = ZsirNLEProfile(rawValue: rawProfile) else {
                throw MCPToolError("profile is final_cut_pro, davinci_resolve or premiere_pro.")
            }
            let projectID = model.fileURL.flatMap { try? ZsirSidecarStore.read(from: ZsirSidecarStore.sidecarURL(for: $0)).projectID } ?? "unsaved-project"
            let report = ZsirNLEExporters.plan(p, profile: profile, projectID: projectID)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(report), let object = try? JSONSerialization.jsonObject(with: data) else {
                throw MCPToolError("Couldn't serialize the handoff report.")
            }
            var preview = object as? [String:Any] ?? [:]
            if p.captionTracks.contains(where:{!$0.hidden}) {
                let pack = try CaptionDelivery.requested(args,project:p,model:model)
                preview["caption_files"] = pack.lanes.map { $0.label+".srt" } + ["captions.ass","captions.json"]
                preview["caption_losses"] = pack.package.losses
            }
            return json(preview)

        case "export_handoff":
            try notInMagic()
            guard let rawProfile = args["profile"] as? String, let profile = ZsirNLEProfile(rawValue: rawProfile) else {
                throw MCPToolError("profile is final_cut_pro, davinci_resolve or premiere_pro.")
            }
            guard let rawPath = args["path"] as? String, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("Give an absolute destination path.")
            }
            let expandedPath = (rawPath as NSString).expandingTildeInPath
            guard expandedPath.hasPrefix("/") else { throw MCPToolError("path must be absolute.") }
            let expectedExtension = profile == .finalCutPro ? "fcpxml" : profile == .davinciResolve ? "otio" : "xml"
            var url = URL(fileURLWithPath: expandedPath)
            if url.pathExtension.isEmpty {
                url.appendPathExtension(expectedExtension)
            } else if url.pathExtension.lowercased() != expectedExtension {
                throw MCPToolError("The destination extension must be .\(expectedExtension) for this profile.")
            }
            let parent = url.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: parent.path) else { throw MCPToolError("The destination folder does not exist.") }
            let projectID = model.fileURL.flatMap { try? ZsirSidecarStore.read(from: ZsirSidecarStore.sidecarURL(for: $0)).projectID } ?? "unsaved-project"
            let title = (args["title"] as? String) ?? model.title
            let pack = p.captionTracks.contains(where:{!$0.hidden}) ? try CaptionDelivery.requested(args,project:p,model:model) : nil
            let folder = CaptionDelivery.unusedFolder(beside:url)
            guard !FileManager.default.fileExists(atPath:url.path) else { throw MCPToolError("Destination already exists.") }
            do {
                try ZsirNLEExporters.check(p,profile:profile,acceptWarnings:args["accept_warnings"] as? Bool == true)
                if let pack { try await pack.write(folder:folder,movie:false) }
                try ZsirNLEExporters.write(project: p, title: title, profile: profile, to: url, projectID: projectID, acceptWarnings: args["accept_warnings"] as? Bool == true)
            } catch {
                throw MCPToolError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            return json(["status": "written", "profile": profile.rawValue, "path": url.path, "caption_folder":pack == nil ? "" : folder.path,
                         "note": "Run plan_handoff and verify the import in the target NLE. Unsupported effects remain in the loss report."])

        case "verify_handoff":
            guard let rawProfile = args["profile"] as? String, let profile = ZsirNLEProfile(rawValue: rawProfile) else {
                throw MCPToolError("profile is final_cut_pro, davinci_resolve or premiere_pro.")
            }
            guard let rawPath = args["path"] as? String, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPToolError("Give an absolute path to the imported exchange file.")
            }
            let expandedPath = (rawPath as NSString).expandingTildeInPath
            guard expandedPath.hasPrefix("/") else { throw MCPToolError("path must be absolute.") }
            let url = URL(fileURLWithPath: expandedPath)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                throw MCPToolError("The exchange file does not exist.")
            }
            let roomURL = model.fileURL ?? FileManager.default.temporaryDirectory.appendingPathComponent("unsaved.room")
            let sidecar = ZsirProjectAdapter.makeSidecar(from: p, roomURL: roomURL)
            let sidecarClips = Dictionary(uniqueKeysWithValues: sidecar.timeline.clips.map { ($0.id, $0) })
            // OTIO and FCP7 intentionally omit native title/solid clips because those formats
            // cannot carry Tan Cut：探咔's title styling. FCPXML keeps them with stable notes.
            let consumedFCPAudio = profile == .finalCutPro ? ZsirNLEExporters.consumedLinkedAudioIDs(p) : []
            let expectedClips = p.clips.filter { clip in
                if consumedFCPAudio.contains(clip.id) { return false }
                return profile == .finalCutPro ? (clip.assetID != nil || clip.kind == .text || clip.kind == .solid) : clip.assetID != nil
            }
            let expected = expectedClips.sorted { $0.id.uuidString < $1.id.uuidString }.map { clip in
                let id = "clip_\(clip.id.uuidString.lowercased())"
                let item = sidecarClips[id]
                let start = item?.startFrame ?? Int64((max(0, clip.start) * Double(sidecar.timeline.frameRate.numerator) / Double(sidecar.timeline.frameRate.denominator)).rounded())
                let end = start + (item?.durationFrames ?? max(1, Int64(((max(0, clip.end) - max(0, clip.start)) * Double(sidecar.timeline.frameRate.numerator) / Double(sidecar.timeline.frameRate.denominator)).rounded())))
                var expected = ZsirHandoffClipSnapshot(id: clip.id.uuidString.lowercased(), startFrame: start, endFrame: end, lossFlags: [])
                if clip.assetID != nil {
                    if profile == .premierePro {
                        expected.sourceStartFrame = item?.sourceStartFrame
                        let r = item?.sourceFrameRate ?? sidecar.timeline.frameRate
                        expected.sourceEndFrame = (item?.sourceStartFrame ?? 0) + max(1, Int64((clip.sourceLength * Double(r.numerator) / Double(r.denominator)).rounded()))
                    } else {
                        let rate = sidecar.timeline.frameRate
                        let source = clip.isFreeze && profile == .finalCutPro ? 0 : clip.sourceStart
                        expected.sourceStartFrame = Int64((source * Double(rate.numerator) / Double(rate.denominator)).rounded())
                        if !clip.isFreeze && !clip.isReversed && clip.ramp == nil && clip.speed == 1 {
                            expected.sourceEndFrame = (expected.sourceStartFrame ?? 0) + end - start
                        }
                    }
                }
                return expected
            }
            do {
                let report = try ZsirNLEReadbackVerifier.verify(profile: profile, fileURL: url, expected: expected,
                                                                 frameRate: sidecar.timeline.frameRate)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                guard let data = try? encoder.encode(report), let object = try? JSONSerialization.jsonObject(with: data) else {
                    throw MCPToolError("Couldn't serialize the NLE readback report.")
                }
                return json(object)
            } catch {
                throw MCPToolError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }

        case "note_media":
            let asset = try assetArg(args, p)
            guard let text = (args["notes"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                throw MCPToolError("Give notes: what's in it, with times.")
            }
            MediaNotes.save(text, for: asset.path, by: client?.name)
            return [["type": "text", "text": "Saved. list_media will show it with \(asset.name)."]]

        case "get_frame":
            guard !p.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            let t = (args["time"] as? Double) ?? draft?.playhead ?? model.playhead
            guard let img = await model.snapshot(of: p, at: t), let tiff = img.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw MCPToolError("Couldn't render a frame at \(t)s.")
            }
            return [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"],
                    ["type": "text", "text": "Frame at \(round3(t))s."]]

        case "add_clip":
            let asset = try assetArg(args, p)
            if args["use_marked_range"] as? Bool == true {
                guard draft?.isTransaction == true,args["source_start"] == nil,args["duration"] == nil,args["track"] == nil,p == model.project else { throw MCPToolError("conflicting_source_range") }
                let source = try model.explicitSource(asset.id)
                let (after,clips) = try model.stagingSource(source,at:double(args["start"]) ?? p.duration)
                try await perform([.change(nil,"Append marked range"){ proj in if proj == p { proj = after } }],model,who,draft)
                return json(["added":clips.map{["id":$0.id.uuidString,"source_start":$0.sourceStart,"start":$0.start,
                                                 "end":$0.end,"frames":Int(($0.duration*p.fps).rounded())] as [String:Any]}])
            }
            let audioOnly = asset.kind == .audio
            let track = try trackArg(args["track"] as? String ?? (audioOnly ? "A1" : "V1"), p, kind: audioOnly ? .audio : .video)
            let start = max(0, (args["start"] as? Double) ?? (p.clips.filter { $0.trackID == track }.map(\.end).max() ?? 0))
            let source = max(0, (args["source_start"] as? Double) ?? 0)
            guard asset.kind == .image || source < asset.duration - 0.05 else { throw MCPToolError("source_start is past the end of \(asset.name) (\(round3(asset.duration))s).") }
            let rest = asset.kind == .image ? 5 : asset.duration - source
            let length = max(1 / p.fps, min((args["duration"] as? Double) ?? rest, asset.kind == .image ? 3600 : rest))
            let audioTrack = audioOnly ? track : (p.freeTrack(.audio, start: start, duration: length) ?? p.audioTracks.first?.id ?? TrackToken.newAudio)
            var clips = model.makeClips(.asset(asset.id), at: p.snapFrame(start), videoTrack: audioOnly ? (p.videoTracks.first?.id ?? track) : track,
                                        audioTrack: audioTrack)
            for i in clips.indices {
                clips[i].sourceStart = asset.kind == .image ? 0 : source
                clips[i].duration = p.snapFrame(length)
            }
            guard !clips.isEmpty else { throw MCPToolError("Couldn't make a clip from \(asset.name).") }
            try await perform([.place(model.withSourceCaptions(clips,in:p), asset: asset.id)], model, who, draft)
            return json(["added": clips.map { ["id": $0.id.uuidString, "track": trackName($0.trackID, now()), "start": round3($0.start), "end": round3($0.end)] }])

        case "add_title":
            let words = (args["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { throw MCPToolError("The title needs some text.") }
            let start = max(0, (args["start"] as? Double) ?? 0)
            let length = max(1 / p.fps, (args["duration"] as? Double) ?? 3)
            let track: UUID
            var edits: [MagicEdit] = []
            if let name = args["track"] as? String {
                track = try trackArg(name, p, kind: .video)
            } else {
                // Above the picture: the first video track (not V1) that's free there.
                let free = p.videoTracks.dropFirst().first { t in !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }
                if let t = free?.id {
                    track = t
                } else if draft != nil {
                    // None free: a new one on top, in the same step as the title.
                    track = UUID()
                    edits.append(addTrackEdit(.video, id: track))
                } else {
                    model.addTrack(.video)
                    track = model.project.videoTracks.last!.id
                }
            }
            var clip = Clip(trackID: track, kind: .text, start: p.snapFrame(start), duration: p.snapFrame(length))
            clip.text.string = ""
            edits += [.place([clip], asset: nil), .type(clip.id, words)]
            try await perform(edits, model, who, draft)
            return json(["added": ["id": clip.id.uuidString, "track": trackName(track, now()), "start": round3(clip.start), "end": round3(clip.end)]])

        case "move_clip":
            let c = try clipArg(args, p)
            let start = max(0, try numArg(args, "start"))
            var tracks: [UUID: UUID] = [:]
            if let name = args["track"] as? String {
                tracks[c.id] = try trackArg(name, p, kind: c.kind.trackKind)
            }
            let ids = Array(p.unlocked(p.linked([c.id])))
            try await perform([.move(ids, from: c.start, to: p.snapFrame(start), tracks: tracks)], model, who, draft)
            return json(clipsJSON(ids, now()))

        case "trim_clip":
            let c = try clipArg(args, p)
            let ids = Array(p.unlocked(p.linked([c.id])))
            var edits: [MagicEdit] = []
            var newStart = c.start, newEnd = c.end
            if let s = args["start"] as? Double {
                // Not before the start of the file.
                let earliest = c.playsSource ? c.start - c.timelineSpan(from: 0, to: c.sourceStart) : 0
                newStart = p.snapFrame(max(max(0, earliest), s))
            }
            if let e = args["end"] as? Double {
                var latest = Double.infinity
                if c.playsSource, let limit = p.sourceLimit(c) { latest = c.start + c.timelineSpan(from: c.sourceStart, to: limit) }
                newEnd = p.snapFrame(min(latest, e))
            }
            guard newEnd - newStart >= 1 / p.fps else { throw MCPToolError("That would leave the clip with no length.") }
            if newStart != c.start { edits.append(.trimHead(ids, from: c.start, to: newStart)) }
            if newEnd != c.end { edits.append(.trimTail(ids, from: c.end, to: newEnd)) }
            guard !edits.isEmpty else { return json(clipsJSON(ids, p)) }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now()))

        case "set_speed":
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let speed = try numArg(args, "speed").clamped(to: 0.05...100)
            let ids = p.unlocked(p.linked([c.id]))
            let label = speed >= 1 ? String(format: "Speed ×%g", speed) : String(format: "Slow ×%g", speed)
            try await perform([.change(c.id, label) { proj in proj.setSpeed(ids: ids, speed: speed) }], model, who, draft)
            return json(clipsJSON(Array(ids), now()))

        case "set_captions":
            let selected = try studioTrack(p,args:args,creating:true)
            guard selected?.locked != true else { throw MCPToolError("locked_object") }
            let requested = args["clip_ids"] as? [String] ?? []
            let given = Set(requested.compactMap(UUID.init(uuidString:)))
            guard given.count == requested.count, given.allSatisfy({ p.clip($0) != nil }) else { throw MCPToolError("invalid_clip_ids") }
            var after = p
            if args["remove"] as? Bool == true {
                guard let t = selected else { throw MCPToolError("no_captions") }
                if given.isEmpty { after.discardTrack(t.id) }
                else {
                    let targets = p.captionTargets(given)
                    guard !targets.isEmpty else { throw MCPToolError("no_captioned_clips") }
                    for i in after.clips.indices where targets.contains(after.clips[i].id) {
                        if t.role == .original { after.clips[i].captioned = nil }
                        else { after.clips[i].captionDubs?[t.id] = nil }
                    }
                }
            } else {
                if !given.isEmpty && selected?.role != .original && selected != nil { throw MCPToolError("translation_requires_source") }
                let targets = p.unlocked(given.isEmpty ? (p.captions == nil ? p.defaultCaptionTargets : []) : p.captionTargets(given))
                if !given.isEmpty, targets.isEmpty { throw MCPToolError("Those clips have no sound to caption.") }
                if p.captions == nil, targets.isEmpty { throw MCPToolError("No original captions. Use recognize_captions first.") }
                if !targets.isEmpty {
                    for c in p.clips where targets.contains(c.id) && c.captionTake == nil {
                        guard let id = c.assetID,let url = model.media.soundURL(id,audioStreamID:c.audioStreamID) else { throw MCPToolError("missing_audio") }
                        if model.media.transcript(id,audioStreamID:c.audioStreamID) == nil {
                            guard Transcripts.available else { throw MCPToolError("Choose a recognition service with recognize_captions.") }
                            _ = await Transcripts.shared.ready(url,audioStreamID:c.audioStreamID)
                            try stillCurrent()
                        }
                    }
                    after.addCaptions(targets)
                }
                guard let track = selected ?? after.captions else { throw MCPToolError("no_captions") }
                let restyle = try captionStyleChange(args)
                after.editTrack(track.id) {
                    restyle(&$0.style)
                    if let hidden = args["hidden"] as? Bool { $0.hidden = hidden }
                    if args["position"] != nil || args["x"] != nil { $0.manuallyPlaced = true }
                    $0.retired = nil
                }
                let edits = args["edit"] as? [[String:Any]] ?? []
                if !edits.isEmpty {
                    let shown = CaptionLayout.blocks(after,track:track.id) { model.media.transcript($0.id,audioStreamID:$0.audioStreamID) }
                    if track.role == .original { after.materialize(shown) }
                    var ids = Set<String>()
                    for edit in edits {
                        guard let text = edit["text"] as? String,text.count <= 4000 else { throw MCPToolError("invalid_caption_text") }
                        var match:CaptionBlock?
                        if let id = edit["cue_id"] as? String {
                            match = shown.first { $0.id == id }
                        } else if let time = double(edit["at"]) {
                            match = shown.first { time >= $0.start && time < $0.end }
                        }
                        guard let row = match,ids.insert(row.id).inserted else { throw MCPToolError("missing_or_duplicate_cue") }
                        if let t = double(edit["at"]),!(t >= row.start && t < row.end) { throw MCPToolError("cue_time_conflict") }
                        if !row.members.isEmpty { after.setCaptionText(row,to:text) }
                        else if !after.changeCue(row,{ $0.revise(text,in:row) }) { throw MCPToolError("stale_caption_cue") }
                    }
                    if track.role == .original { model.mirrorOriginalEdits(shown.filter { ids.contains($0.id) },in:&after) }
                }
            }
            let result = after
            try await perform([.change(nil,"Captions") { proj in if proj == p { proj = result } }],model,who,draft)
            return json(["captions":captionsJSON(now(),model,trackID:selected?.id),"track_count":now().captionTracks.count])

        case "set_caption_splits":
            guard let track = try studioTrack(p,args:args),track.role == .original,!track.locked else { throw MCPToolError("choose_unlocked_original") }
            let requestedIDs = Set((args["clip_ids"] as? [String] ?? []).compactMap(UUID.init(uuidString:)))
            let targetIDs = requestedIDs.isEmpty
                ? Set(p.captionedClips.map(\.id))
                : requestedIDs.intersection(Set(p.captionedClips.map(\.id)))
            if !requestedIDs.isEmpty, targetIDs.isEmpty { throw MCPToolError("clip_ids aren't captioned audio clips from get_project.") }
            let rows = args["splits"] as? [[String: Any]] ?? []
            var parsed: [CaptionSplit] = []
            for row in rows {
                guard let idText = row["clip_id"] as? String, let clipID = UUID(uuidString: idText),
                      let after = double(row["after_source"]), targetIDs.contains(clipID) else {
                    throw MCPToolError("Each split needs a captioned clip_id and after_source.")
                }
                guard let clip = p.clip(clipID), after >= clip.sourceStart - 0.001,
                      after < clip.sourceStart + clip.sourceLength - 0.001 else {
                    throw MCPToolError("A split is outside its clip's source range.")
                }
                parsed.append(CaptionSplit(clipID: clipID, afterSource: after))
            }
            var unique = Set<String>()
            parsed = parsed.filter { unique.insert("\($0.clipID.uuidString):\($0.afterSource)").inserted }
            let replace = args["replace"] as? Bool ?? true
            var updated = p
            try updated.applyManualBoundaries(parsed,targets:targetIDs,replace:replace)
            let result = updated
            try await perform([.change(targetIDs.first, "Semantic caption breaks") { proj in
                for i in proj.clips.indices where targetIDs.contains(proj.clips[i].id) {
                    proj.clips[i].captionSheet = result.clips[i].captionSheet
                }
                var all = replace ? (proj.captionSplits ?? []).filter { !targetIDs.contains($0.clipID) } : (proj.captionSplits ?? [])
                all.append(contentsOf: parsed)
                all.sort { ($0.clipID.uuidString, $0.afterSource) < ($1.clipID.uuidString, $1.afterSource) }
                proj.captionSplits = all.isEmpty ? nil : all
            }], model, who, draft)
            return json(["splits": parsed.map { ["clip_id": $0.clipID.uuidString, "after_source": round3($0.afterSource)] },
                         "captions": captionsJSON(draft?.project ?? model.project, model)])

        case "set_speed_ramp":
            let c = try clipArg(args, p)
            guard c.playsSource else { throw MCPToolError("Only video and sound clips have a speed.") }
            let ids = p.unlocked(p.linked([c.id]))
            func number(_ k: String) -> Double? { (args[k] as? Double) ?? (args[k] as? Int).map(Double.init) }
            if args["remove"] as? Bool == true {
                try await perform([.change(c.id, "No ramp") { proj in proj.retime(ids: ids) { $0.ramp = nil } }], model, who, draft)
                return json(clipsJSON(Array(ids), now()))
            }
            guard let speed = number("speed")?.clamped(to: 0.05...100) else { throw MCPToolError("speed is needed (or remove: true).") }
            let s0 = c.sourceStart, L = max(1e-6, c.sourceLength), s1 = s0 + L
            let ease = max(0.04, number("ease") ?? 0.4)
            let around = (number("around") ?? 1).clamped(to: 0.05...100)
            let from = number("from").map { min(max($0, s0), s1) }
            let to = number("to").map { min(max($0, from ?? s0), s1) }
            guard from != nil || to != nil else { throw MCPToolError("Give from and/or to (seconds in the file); for one speed throughout, use set_speed.") }
            let f = { (s: Double) in min(1, max(0, (s - s0) / L)) }
            var points = (0.0, 0.0, 1.0, 1.0)
            if let from, from > s0 + 1e-3 { points.0 = f(from - ease); points.1 = f(from) }
            if let to, to < s1 - 1e-3 { points.2 = f(to); points.3 = f(to + ease) }
            if points.1 - points.0 < 0.001, points.3 - points.2 < 0.001 { throw MCPToolError("That ramp would sit outside the clip: from and to should be inside its part of the file (\(String(format: "%.2f", s0))–\(String(format: "%.2f", s1))s).") }
            let label = speed < around ? "Slow-mo ramp" : "Speed ramp"
            try await perform([.change(c.id, label) { proj in
                proj.setRamp(ids: ids, speed: speed, points: points, start: around, end: around)
            }], model, who, draft)
            return json(clipsJSON(Array(ids), now()))

        case "split_clip":
            let c = try clipArg(args, p)
            let at = p.snapFrame(try numArg(args, "at"))
            guard at > c.start + 0.5 / p.fps, at < c.end - 0.5 / p.fps else { throw MCPToolError("\(round3(at))s isn't inside the clip (\(round3(c.start))–\(round3(c.end))).") }
            let ids = Array(p.unlocked(p.linked([c.id])))
            var pieces: [UUID: UUID] = [:]
            for id in ids { pieces[id] = UUID() }
            try await perform([.blade(ids, at: at, pieces: pieces, link: UUID())], model, who, draft)
            return json(["left": clipsJSON(ids, now()), "right": clipsJSON(ids.compactMap { pieces[$0] }, now())])

        case "delete_clips":
            let raw = args["clip_ids"] as? [String] ?? []
            let ids = try raw.map { s -> UUID in
                guard let id = UUID(uuidString: s), p.clip(id) != nil else { throw MCPToolError("No clip with id \(s).") }
                return id
            }
            let all = Array(p.unlocked(p.linked(Set(ids))))
            guard !all.isEmpty else { throw MCPToolError("Nothing to delete (locked tracks?).") }
            try await perform([.remove(all, ripple: args["ripple"] as? Bool ?? false)], model, who, draft)
            return text("Deleted \(all.count) clip\(all.count == 1 ? "" : "s").")

        case "remove_range":
            let a = p.snapFrame(try numArg(args, "start")), b = p.snapFrame(try numArg(args, "end"))
            guard a >= 0, b > a + 0.5 / p.fps else { throw MCPToolError("end has to be after start (and start 0 or more).") }
            let tracks: Set<UUID>
            if let names = args["tracks"] as? [String], !names.isEmpty {
                tracks = Set(try names.map { try trackArg($0, p, kind: $0.uppercased().hasPrefix("A") ? .audio : .video) })
            } else {
                tracks = Set((p.videoTracks + p.audioTracks).filter { !$0.locked }.map(\.id))
            }
            guard !tracks.isEmpty else { throw MCPToolError("Every track is locked.") }
            try await perform([.change(nil, "Ripple Delete") { $0.rippleRemove(from: a, to: b, tracks: tracks) }], model, who, draft)
            return text("Took \(round3(b - a))s out (\(round3(a))–\(round3(b))s) on \(tracks.count) track\(tracks.count == 1 ? "" : "s"); everything after it moved up.")

        case "set_grade":
            let raw = args["clip_ids"] as? [String] ?? (args["clip_id"] as? String).map { [$0] } ?? []
            var edits: [MagicEdit] = []
            for s in raw {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s).") }
                guard c.kind != .audio else { throw MCPToolError("\(p.name(of: c)) is sound; it has no color.") }
                guard c.kind == .video || c.kind == .image else {
                    throw MCPToolError("\(p.name(of: c)) is a \(c.kind == .text ? "title: its color, outline and shadow are set with set_title_style" : "solid: its color is set with set_solid_color"), not graded.")
                }
                if let look = args["look"] as? String {
                    if look.lowercased() == "none" {
                        edits.append(.change(id, "No look") { proj in
                            if let i = proj.index(of: id) { var g = proj.clips[i].grade ?? ColorGrade(); g.look = nil; proj.clips[i].grade = g.isNeutral ? nil : g }
                        })
                    } else {
                        let path = (look as NSString).expandingTildeInPath
                        if BuiltInLook.named(look) == nil, path.lowercased().hasSuffix(".cube") {
                            guard FileManager.default.fileExists(atPath: path) else { throw MCPToolError("No file at \(path).") }
                            guard GradeBaker.cubeFile(path) != nil else {
                                throw MCPToolError("\((path as NSString).lastPathComponent) isn't a 3D .cube LUT Tan Cut：探咔 can read (it needs a LUT_3D_SIZE line and that many³ rows of three numbers).")
                            }
                        }
                        guard BuiltInLook.named(look) != nil || (path.lowercased().hasSuffix(".cube") && GradeBaker.cubeFile(path) != nil) else {
                            throw MCPToolError("No look called \(look). list_looks has the built-in ones.")
                        }
                        edits.append(.look(id, name: BuiltInLook.named(look) != nil ? look : path))
                    }
                }
                for key in MagicGradeKey.allCases {
                    let field = key == .exposure ? "exposure" : key == .contrast ? "contrast" : "saturation"
                    if let v = args[field] as? Double { edits.append(.grade(id, key, to: v.clamped(to: key.range))) }
                }
                let intensity = args["look_intensity"] as? Double, temp = args["temperature"] as? Double, tint = args["tint"] as? Double
                let lows = args["shadows_level"] as? Double, mids = args["midtones_level"] as? Double, highs = args["highlights_level"] as? Double
                let enabled = args["enabled"] as? Bool
                let expects = try (args["look_expects"] as? String).map { v -> Bool in
                    guard v == "log" || v == "rec709" else { throw MCPToolError("look_expects is log or rec709.") }
                    return v == "log"
                }
                if intensity != nil || temp != nil || tint != nil || lows != nil || mids != nil || highs != nil || enabled != nil || expects != nil {
                    edits.append(.change(id, "Color") { proj in
                        guard let i = proj.index(of: id) else { return }
                        var g = proj.clips[i].grade ?? ColorGrade()
                        if let intensity { g.lookIntensity = intensity.clamped(to: 0...1) }
                        if let temp { g.temperature = temp.clamped(to: -50...50) }
                        if let tint { g.tint = tint.clamped(to: -50...50) }
                        if let lows { g.shadowsLevel = lows.clamped(to: -100...100) }
                        if let mids { g.midtonesLevel = mids.clamped(to: -100...100) }
                        if let highs { g.highlightsLevel = highs.clamped(to: -100...100) }
                        if let enabled { g.off = !enabled }
                        if let expects { g.lookIsLog = expects ? true : nil }
                        proj.clips[i].grade = g.isNeutral ? nil : g
                    })
                }
            }
            guard !edits.isEmpty else { throw MCPToolError("Nothing to change: give clip_ids and at least one setting.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(raw.compactMap(UUID.init(uuidString:)), now()))

        case "set_audio":
            let c = try clipArg(args, p)
            var edits: [MagicEdit] = []
            if let g = args["gain_db"] as? Double { edits.append(.gain(c.id, from: c.gainDB, to: g.clamped(to: -60...12))) }
            if let f = args["fade_in"] as? Double { edits.append(.fadeIn(c.id, to: max(0, min(f, c.duration)))) }
            if let f = args["fade_out"] as? Double { edits.append(.fadeOut(c.id, to: max(0, min(f, c.duration)))) }
            guard !edits.isEmpty else { throw MCPToolError("Give gain_db, fade_in or fade_out.") }
            try await perform(edits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_transition":
            let c = try clipArg(args, p)
            let kindName = args["kind"] as? String ?? "dissolve"
            if kindName == "none" {
                try await perform([.change(c.id, "No transition") { proj in if let i = proj.index(of: c.id) { proj.clips[i].transitionIn = nil } }], model, who, draft)
            } else {
                guard let kind = TransitionKind(rawValue: kindName) else { throw MCPToolError("kind is dissolve, dipToBlack, wipe or none.") }
                guard p.clips.contains(where: { $0.trackID == c.trackID && $0.id != c.id && abs($0.end - c.start) < 1e-3 }) else {
                    throw MCPToolError("Nothing ends where this clip starts on its track, so there's nothing to transition from.")
                }
                let t = Transition(kind: kind, duration: max(0.04, (args["duration"] as? Double) ?? 0.5))
                try await perform([.transition(c.id, t)], model, who, draft)
            }
            return json(clipsJSON([c.id], now()))

        case "add_track":
            let kind: TrackKind = (args["kind"] as? String) == "audio" ? .audio : .video
            if let draft { draft.apply([addTrackEdit(kind, id: UUID())]) } else { model.addTrack(kind) }
            let tracks = now().tracks(kind)
            return text("Added \(kind == .video ? "V" : "A")\(tracks.count).")

        case "set_sequence":
            var size: (Int, Int)?
            if let w = args["width"] as? Int, let h = args["height"] as? Int {
                guard w >= 16, h >= 16, w <= 8192, h <= 8192 else { throw MCPToolError("Width and height are 16…8192.") }
                size = (w, h)
            }
            let fps = (args["fps"] as? Double).map(EditorModel.standardFPS)
            let hdr = args["hdr"] as? Bool
            if let draft {
                draft.apply([.change(nil, "Sequence") { proj in
                    if let size { proj.width = size.0; proj.height = size.1 }
                    if let fps { proj.fps = fps }
                    if let hdr { proj.hdr = hdr ? true : nil }
                    proj.settingsLocked = true
                }])
            } else {
                if let size { model.setSequence(width: size.0, height: size.1) }
                if let fps { model.setFPS(fps) }
                if let hdr { model.setHDR(hdr) }
            }
            let q = now()
            return json(["width": q.width, "height": q.height, "fps": q.fps, "hdr": q.isHDR])

        case "playback":
            if let draft {
                // Nothing plays during a Magic edit; seeking moves get_frame's default time.
                if args["action"] as? String == "seek" { draft.playhead = max(0, try numArg(args, "time")) }
                return text("Playhead at \(String(format: "%.3f", draft.playhead))s. Playback is off while making a Magic edit; use get_frame to see the cut.")
            }
            switch args["action"] as? String {
            case "play": model.play()
            case "pause": model.pause()
            case "seek": model.seek(to: max(0, try numArg(args, "time")))
            default: throw MCPToolError("action is play, pause or seek.")
            }
            return text("Playhead at \(String(format: "%.3f", model.playhead))s, \(model.isPlaying ? "playing" : "paused").")

        case "history":
            if let draft {
                switch args["action"] as? String {
                case "undo":
                    guard draft.canUndo else { throw MCPToolError("Nothing to undo.") }
                    draft.undo()
                case "redo":
                    guard draft.canRedo else { throw MCPToolError("Nothing to redo.") }
                    draft.redo()
                default: throw MCPToolError("action is undo or redo.")
                }
                return text("Done. \(draft.project.clips.count) clips on the timeline.")
            }
            switch args["action"] as? String {
            case "undo":
                guard model.canUndo else { throw MCPToolError("Nothing to undo.") }
                model.undo()
            case "redo":
                guard model.canRedo else { throw MCPToolError("Nothing to redo.") }
                model.redo()
            default: throw MCPToolError("action is undo or redo.")
            }
            return text("Done. \(model.project.clips.count) clips on the timeline.")

        case "auto_edit":
            try notInMagic()
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 50_000_000) }
            MagicShow.start(model: model, fromMouse: false)
            try? await Task.sleep(nanoseconds: 100_000_000)
            while MagicShow.isRunning || MagicState.shared.busy { try? await Task.sleep(nanoseconds: 100_000_000) }
            return json(projectJSON(model.project, title: model.title, playhead: model.playhead))

        case "save_project":
            try notInMagic()
            guard model.fileURL != nil else { throw MCPToolError("This project has never been saved; ask the person to save it (File > Save).") }
            try await model.saveForAgent(stamp:target,connected:connected)
            return text("Saved.")

        default:
            if let out = try await callMore(name, args, model: model, who: who, draft: draft) { return out }
            throw MCPToolError("No tool called \(name).")
        }
    }

    // MARK: Performing

    /// Plays edits with the agent's cursor and waits until they're done; during a Magic edit, just
    /// makes them in the draft.
    static func perform(_ edits: [MagicEdit], _ model: EditorModel, _ who: String, _ draft: MCPDraft?) async throws {
        if let draft { return draft.apply(edits) }
        reveal(edits, model)
        let color = Self.color(for: who)
        let start = AgentPresence.shared.take(who)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            Task { @MainActor in
                await MagicShow.perform(model: model, edits: edits, as: MagicShow.Performer(name: who, color: color, start: start) { _ in
                    cont.resume()
                })
            }
        }
    }

    /// Scrolls the timeline so what's being edited is in view.
    static func reveal(_ edits: [MagicEdit], _ model: EditorModel) {
        var times: [Double] = []
        for e in edits {
            switch e {
            case .place(let clips, _): times += clips.flatMap { [$0.start, $0.end] }
            case .move(_, let from, let to, _): times += [from, to]
            case .trimHead(_, let from, let to), .trimTail(_, let from, let to): times += [from, to]
            case .blade(_, let at, _, _): times.append(at)
            default: times += e.clipIDs.compactMap { model.project.clip($0) }.flatMap { [$0.start, $0.end] }
            }
        }
        guard let lo = times.min(), let hi = times.max() else { return }
        let v = model.view
        let first = Double(v.scrollX / v.pps), last = Double((v.scrollX + v.viewWidth) / v.pps)
        guard lo < first || hi > last else { return }
        if hi - lo > last - first {
            model.setView(pps: (v.viewWidth - 80) / CGFloat(max(1, hi - lo)), scrollX: CGFloat(lo) * ((v.viewWidth - 80) / CGFloat(max(1, hi - lo))) - 40)
        } else {
            model.setView(scrollX: CGFloat(lo) * v.pps - v.viewWidth * 0.2)
        }
    }

    /// Claude in its orange, OpenAI's agents in their green, anyone else in a colour of their own.
    static func color(for name: String) -> NSColor {
        switch name {
        case "Claude": return NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        case "Codex", "ChatGPT": return NSColor(srgbRed: 0.06, green: 0.64, blue: 0.50, alpha: 1)
        case "Antigravity": return NSColor(srgbRed: 0.30, green: 0.55, blue: 0.96, alpha: 1)
        default:
            var h: UInt64 = 1469598103934665603
            for b in name.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            return NSColor(hue: CGFloat(h % 360) / 360, saturation: 0.65, brightness: 0.95, alpha: 1)
        }
    }

    // MARK: Arguments

    private static func numArg(_ args: [String: Any], _ key: String) throws -> Double {
        if let d = args[key] as? Double { return d }
        if let i = args[key] as? Int { return Double(i) }
        throw MCPToolError("\(key) is needed, in seconds.")
    }

    private static func assetArg(_ args: [String: Any], _ p: Project) throws -> MediaAsset {
        guard let s = args["asset_id"] as? String else { throw MCPToolError("asset_id is needed (see list_media).") }
        guard let a = p.assets.first(where: { $0.id.uuidString == s.uppercased() || $0.name == s }) else {
            throw MCPToolError("No library item with id \(s). list_media has them.")
        }
        return a
    }

    private static func clipArg(_ args: [String: Any], _ p: Project) throws -> Clip {
        guard let s = args["clip_id"] as? String else { throw MCPToolError("clip_id is needed (see get_project).") }
        guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s). get_project has them.") }
        guard !p.isLocked(c.trackID) else { throw MCPToolError("That clip is on a locked track.") }
        return c
    }

    private static func trackArg(_ name: String, _ p: Project, kind: TrackKind) throws -> UUID {
        let n = name.uppercased().trimmingCharacters(in: .whitespaces)
        let prefix = kind == .video ? "V" : "A"
        guard n.hasPrefix(prefix), let i = Int(n.dropFirst()), i >= 1 else {
            throw MCPToolError("\(name) isn't a \(kind == .video ? "video track (V1, V2…)" : "audio track (A1, A2…)").")
        }
        let tracks = p.tracks(kind)
        guard i <= tracks.count else { throw MCPToolError("There's no \(n); there are \(tracks.count). add_track adds one.") }
        guard !tracks[i - 1].locked else { throw MCPToolError("\(n) is locked.") }
        return tracks[i - 1].id
    }

    // MARK: JSON

    /// Three decimal places, written as such ("5.417", not "5.4169999999999998").
    static func round3(_ v: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.3f", v)) }

    static func trackName(_ id: UUID, _ p: Project) -> String {
        if let i = p.trackIndex(id, kind: .video) { return "V\(i + 1)" }
        if let i = p.trackIndex(id, kind: .audio) { return "A\(i + 1)" }
        return "?"
    }

    /// A transcript in file seconds: sentences, the pauses between talking (and before and after it), and
    /// words if asked for.
    private static func transcriptJSON(_ t: Transcript, asset a: MediaAsset, words: Bool) -> [String: Any] {
        var d: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name, "duration": round3(a.duration)]
        guard !t.isEmpty else {
            d["status"] = "no_speech"
            d["note"] = "Nobody talks in it (or only music or noise)."
            return d
        }
        d["status"] = "ready"
        d["language"] = t.language
        d["times"] = "Seconds in the file. A clip plays the file from its source_start."
        d["sentences"] = t.sentences().map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }
        // Silence of half a second or more, which is where cuts can go (filler like "um" isn't written
        // out, so it shows as a pause).
        let talk = t.speech()
        var pauses: [[String: Any]] = []
        var at = 0.0
        for s in talk {
            if s.start - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(s.start)]) }
            at = s.end
        }
        if a.duration - at >= 0.5 { pauses.append(["start": round3(at), "end": round3(a.duration)]) }
        d["pauses"] = pauses
        if words { d["words"] = t.words.map { [round3($0.start), round3($0.end), $0.text] as [Any] } }
        return d
    }

    private static func assetJSON(_ a: MediaAsset) -> [String: Any] {
        var d: [String: Any] = ["id": a.id.uuidString, "name": a.name, "kind": a.kind.rawValue, "path": a.path]
        if a.kind != .image { d["duration"] = round3(a.duration) }
        if a.kind != .audio { d["width"] = a.width; d["height"] = a.height }
        if a.kind == .video { d["fps"] = round3(a.fps); d["has_audio"] = a.hasAudio }
        return d
    }

    /// A library item with whether people talk in it (once it's been heard), for list_media.
    @MainActor private static func assetJSON(_ a: MediaAsset, media: MediaStore, common: Set<String> = []) -> [String: Any] {
        var d = assetJSON(a)
        if let s = media.sceneTags(a.id) {
            let shows = s.top(20).filter { !common.contains($0) }.prefix(8)
            if !shows.isEmpty { d["shows"] = Array(shows) }
        }
        if let n = MediaNotes.note(for: a.path) { d["notes"] = n.text }
        if let t = media.transcript(a.id,audioStreamID:a.audioStreamID) {
            d["speech"] = !t.isEmpty
            if !t.isEmpty { d["says"] = String(t.text.prefix(120)) + (t.text.count > 120 ? "…" : "") }
        }
        return d
    }

    private static func clipsJSON(_ ids: [UUID], _ p: Project) -> [[String: Any]] {
        ids.compactMap { p.clip($0) }.map { clipJSON($0, p) }
    }

    private static func clipJSON(_ c: Clip, _ p: Project) -> [String: Any] {
        var d: [String: Any] = ["id": c.id.uuidString, "name": p.name(of: c), "kind": c.kind.rawValue, "track": trackName(c.trackID, p),
                                "start": round3(c.start), "end": round3(c.end), "duration": round3(c.duration)]
        if c.kind.usesSource { d["source_start"] = round3(c.sourceStart); d["asset_id"] = c.assetID?.uuidString ?? "" }
        if c.speed != 1 { d["speed"] = c.speed }
        if c.isRamped, let r = c.ramp {
            // Speed ramp, in seconds of the file (as set_speed_ramp takes them): `speed` from `from` to `to`,
            // easing from `start_speed` before and to `end_speed` after.
            d["speed_ramp"] = ["from": r.inTo, "to": r.outFrom, "ease_in": r.inTo - r.inFrom, "ease_out": r.outTo - r.outFrom,
                               "start_speed": r.startSpeed, "end_speed": r.endSpeed]
        }
        if c.isReversed { d["reversed"] = true }
        if c.isFreeze { d["freeze_frame"] = true }
        if let link = c.linkID, let other = p.clips.first(where: { $0.linkID == link && $0.id != c.id }) { d["linked_to"] = other.id.uuidString }
        if c.kind == .audio || c.gainDB != 0 { d["gain_db"] = round3(c.gainDB) }
        if c.fadeIn > 0 { d["fade_in"] = round3(c.fadeIn) }
        if c.fadeOut > 0 { d["fade_out"] = round3(c.fadeOut) }
        if let t = c.transitionIn { d["transition_in"] = ["kind": t.kind.rawValue, "duration": t.duration] }
        if c.kind == .text {
            d["text"] = c.text.string
            var style: [String: Any] = ["font": c.text.fontName.isEmpty ? "System" : c.text.fontName, "size": round3(c.text.size), "bold": c.text.bold,
                                        "color": hex(c.text.color), "x": round3(c.text.x), "y": round3(c.text.y)]
            if let t = c.text.tracking { style["tracking"] = round3(t) }
            if let s = c.text.shadow {
                style["shadow"] = ["on": s.on, "color": hex(s.color), "opacity": round3(s.opacity), "blur": round3(s.blur),
                                   "spread": round3(s.spread), "distance": round3(s.distance), "angle": round3(s.angle ?? 180)] as [String: Any]
            }
            d["style"] = style
        }
        if c.kind == .solid { d["color"] = hex(c.color) }
        if let tf = c.transform, !tf.isIdentity {
            var t: [String: Any] = ["scale": round3(tf.scale), "x": round3(tf.x), "y": round3(tf.y)]
            // An animated zoom: seconds into the clip that it moves in and out.
            if let z = tf.zoom {
                var zd: [String: Any] = ["mode": z.mode == .zoomIn ? "in" : z.mode == .zoomOut ? "out" : "in_out", "smooth": z.smooth]
                if let from = z.from { zd["from"] = round3(from) }
                if z.mode != .zoomOut { zd["in"] = [round3(z.p1), round3(z.p2)] }
                if z.mode != .zoomIn { zd["out"] = [round3(z.p3), round3(z.p4)] }
                t["zoom"] = zd
            }
            if let xm = tf.xMove {
                var xd: [String: Any] = ["mode": xm.mode == .zoomIn ? "in" : xm.mode == .zoomOut ? "out" : "in_out", "from": round3(xm.from), "smooth": xm.smooth]
                if xm.mode != .zoomOut { xd["in"] = [round3(xm.p1), round3(xm.p2)] }
                if xm.mode != .zoomIn { xd["out"] = [round3(xm.p3), round3(xm.p4)] }
                t["x_move"] = xd
            }
            if let ym = tf.yMove {
                var yd: [String: Any] = ["mode": ym.mode == .zoomIn ? "in" : ym.mode == .zoomOut ? "out" : "in_out", "from": round3(ym.from), "smooth": ym.smooth]
                if ym.mode != .zoomOut { yd["in"] = [round3(ym.p1), round3(ym.p2)] }
                if ym.mode != .zoomIn { yd["out"] = [round3(ym.p3), round3(ym.p4)] }
                t["y_move"] = yd
            }
            d["transform"] = t
        }
        // Added effects (an "on": false one is kept but not drawn).
        if let m = c.mask {
            d["mask"] = ["on": m.on, "x": round3(m.x), "y": round3(m.y), "width": round3(m.width), "height": round3(m.height),
                         "feather": round3(m.feather), "corners": round3(m.corners),
                         "shadow": round3(m.shadow ?? 0)] as [String: Any]
        }
        if let hs = c.hueSaturation {
            var ranges: [String: Any] = [:]
            for (r, v) in hs.shifts where !v.isZero { ranges[r.rawValue] = ["hue": v.hue, "saturation": v.saturation, "lightness": v.lightness] }
            d["hue_saturation"] = ["on": hs.on, "ranges": ranges] as [String: Any]
        }
        if let lv = c.levels { d["levels"] = ["on": lv.on, "black": lv.black, "white": lv.white, "midtones": (lv.midPoint * 10).rounded() / 10] as [String: Any] }
        if let e = c.voiceIsolation { d["voice_isolation"] = ["on": e.on, "amount": e.amount] as [String: Any] }
        if let e = c.eq {
            d["equalizer"] = ["on": e.on, "preset": e.preset.map(\.key) ?? "custom", "bass": e.bass, "mid": e.mid, "treble": e.treble,
                              "low_cut": e.cutRumble] as [String: Any]
        }
        if let b = c.blend { d["blend"] = ["on": b.on, "mode": b.mode.key, "opacity": round3(b.opacity)] as [String: Any] }
        if let g = c.grain { d["grain"] = ["on": g.on, "amount": round3(g.amount), "size": round3(g.size), "roughness": round3(g.roughness), "chroma": round3(g.colour)] as [String: Any] }
        if let k = c.greenScreen {
            d["green_screen"] = ["on": k.on, "screen": k.blue ? "blue" : "green", "threshold": round3(k.threshold), "feather": round3(k.feather)] as [String: Any]
        }
        if let s = c.dropShadow {
            d["drop_shadow"] = ["on": s.on, "color": hex(s.color), "opacity": round3(s.opacity), "blur": round3(s.blur), "spread": round3(s.spread), "distance": round3(s.distance),
                               "angle": round3(s.angle ?? 180)] as [String: Any]
        }
        if let g = c.grade {
            var gd: [String: Any] = [:]
            if let look = g.look { gd["look"] = g.lookLabel; if look != g.lookLabel { gd["look_file"] = look } }
            if g.lookIntensity != 1 { gd["look_intensity"] = g.lookIntensity }
            if g.hasCubeLook, g.lookIsLog == true { gd["look_expects"] = "log" }
            if g.off { gd["enabled"] = false }
            for (k, v) in [("exposure", g.exposure), ("contrast", g.contrast), ("saturation", g.saturation), ("temperature", g.temperature), ("tint", g.tint),
                           ("shadows_level", g.shadowsLevel), ("midtones_level", g.midtonesLevel), ("highlights_level", g.highlightsLevel)] where v != 0 {
                gd[k] = round3(v)
            }
            d["grade"] = gd
        }
        return d
    }

    /// A new empty track with a known id, so the same edit makes the same track when it's played back.
    private static func addTrackEdit(_ kind: TrackKind, id: UUID) -> MagicEdit {
        .change(nil, kind == .video ? "Add video track" : "Add audio track") { proj in
            var t = Track(kind: kind)
            t.id = id
            if kind == .video { proj.videoTracks.append(t) } else { proj.audioTracks.append(t) }
        }
    }

    private static func projectJSON(_ p: Project, title: String, playhead: Double) -> [String: Any] {
        func labelled(_ d: [String: Any], _ t: Track) -> [String: Any] {
            guard let label = t.name, !label.isEmpty else { return d }
            return d.merging(["label": label]) { $1 }
        }
        let tracks = p.videoTracks.enumerated().reversed().map { i, t in
            labelled(["name": "V\(i + 1)", "kind": "video", "hidden": t.hidden, "locked": t.locked], t)
        } + p.audioTracks.enumerated().map { i, t in
            labelled(["name": "A\(i + 1)", "kind": "audio", "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": t.gainDB], t)
        }
        let clips = p.clips.sorted {
            (trackName($0.trackID, p), $0.start) < (trackName($1.trackID, p), $1.start)
        }.map { clipJSON($0, p) }
        return [
            "name": title,
            "sequence": ["width": p.width, "height": p.height, "fps": p.fps, "hdr": p.isHDR, "duration": round3(p.duration)],
            "playhead": round3(playhead),
            "tracks": tracks,
            "clips": clips,
            "markers": p.markerList.map { ["id": $0.id.uuidString, "time": round3($0.time), "name": $0.name, "color": $0.tint.rawValue] },
            "in_out": p.playRange.map { ["in": round3($0.start), "out": round3($0.end)] } ?? NSNull(),
            "captions": p.captions.map { c in
                var d = captionStyleJSON(c.style)
                d["hidden"] = c.hidden
                d["clip_ids"] = p.captionedClips.map(\.id.uuidString)
                return d
            } ?? NSNull(),
            "multicam_groups": p.multicamGroups?.map { group in
                ["id": group.id.uuidString, "name": group.name,
                 "reference_asset_id": group.referenceAssetID.uuidString,
                 "members": group.members.map { ["asset_id": $0.assetID.uuidString,
                                                   "offset_ms": $0.offsetMilliseconds,
                                                   "confidence": round3($0.confidence), "status": $0.status] as [String: Any] }] as [String: Any]
            } ?? [],
        ]
    }

    /// The caption track and its captions, as set_captions returns them.
    @MainActor private static func captionsJSON(_ p: Project, _ model: EditorModel,trackID:UUID? = nil) -> Any {
        guard let track = p.captionTracks.first(where:{$0.id == (trackID ?? p.captions?.id)}) else { return NSNull() }
        let blocks = CaptionLayout.blocks(p,track:track.id) { model.media.transcript($0.id,audioStreamID:$0.audioStreamID) }
        var out = captionStyleJSON(track.style)
        out["hidden"] = track.hidden
        out["clip_ids"] = p.captionedClips.map(\.id.uuidString)
        out["count"] = blocks.count
        out["captions"] = blocks.prefix(60).map { ["start": round3($0.start), "end": round3($0.end), "text": $0.text] }
        return out
    }

    /// The look all captions share: what's always given, and the rest when it's set.
    static func captionStyleJSON(_ s: CaptionStyle) -> [String: Any] {
        var d: [String: Any] = ["size": s.size, "position": s.y, "highlight": s.highlight, "color": hex(s.textColor),
                                "highlight_color": hex(s.highlightColor), "outline": s.outline, "outline_color": hex(s.outlineColor)]
        if let v = s.fontName, !v.isEmpty { d["font"] = v }
        if s.bold == false { d["bold"] = false }
        if let v = s.tracking { d["tracking"] = round3(v) }
        if let sh = s.shadow {
            d["shadow"] = ["on": sh.on, "color": hex(sh.color), "opacity": round3(sh.opacity), "blur": round3(sh.blur),
                           "spread": round3(sh.spread), "distance": round3(sh.distance), "angle": round3(sh.angle ?? 180)] as [String: Any]
        }
        if s.alignment != .center { d["align"] = s.alignment.rawValue }
        if let v = s.x { d["x"] = round3(v) }
        if s.reveals { d["reveal"] = true }
        return d
    }

    /// set_captions' settings for the look all captions share, as one change to it.
    private static func captionStyleChange(_ args: [String: Any]) throws -> (inout CaptionStyle) -> Void {
        var steps: [(inout CaptionStyle) -> Void] = []
        if let v = double(args["size"]) { steps.append { $0.size = v.clamped(to: CaptionStyle.sizeRange) } }
        if let v = double(args["position"]) { steps.append { $0.y = v.clamped(to: 0.1...0.95) } }
        if let v = args["highlight"] as? Bool { steps.append { $0.highlight = v } }
        if let v = (args["font"] as? String)?.trimmingCharacters(in: .whitespaces) {
            if !v.isEmpty, v.lowercased() != "system", !NSFontManager.shared.availableFontFamilies.contains(where: { $0.caseInsensitiveCompare(v) == .orderedSame }) {
                throw MCPToolError("There's no font family called \(v) on this Mac.")
            }
            let family = NSFontManager.shared.availableFontFamilies.first { $0.caseInsensitiveCompare(v) == .orderedSame }
            steps.append { $0.fontName = family }
        }
        if let v = args["bold"] as? Bool { steps.append { $0.bold = v ? nil : false } }
        if let v = double(args["tracking"]) { steps.append { $0.tracking = v == 0 ? nil : v.clamped(to: CaptionStyle.trackingRange) } }
        if let c = try colorArg(args["color"]) { steps.append { $0.textColor = c } }
        if let c = try colorArg(args["highlight_color"]) { steps.append { $0.highlightColor = c } }
        if let v = args["outline"] as? Bool { steps.append { $0.outline = v } }
        if let c = try colorArg(args["outline_color"]) { steps.append { $0.outlineColor = c } }
        let color = try colorArg(args["shadow_color"]), opacity = double(args["shadow_opacity"]), blur = double(args["shadow_blur"])
        let spread = double(args["shadow_spread"])
        let distance = double(args["shadow_distance"]), angle = double(args["shadow_angle"]), on = args["shadow"] as? Bool
        if on != nil || color != nil || opacity != nil || blur != nil || spread != nil || distance != nil || angle != nil {
            steps.append { s in
                var sh = s.shadow ?? TextShadow()
                sh.on = on ?? true
                if let color { sh.color = color }
                if let opacity { sh.opacity = opacity.clamped(to: 0...1) }
                if let blur { sh.blur = blur.clamped(to: 0...60) }
                if let spread { sh.spread = spread.clamped(to: -20...20) }
                if let distance { sh.distance = distance.clamped(to: 0...60) }
                if let angle { sh.angle = angle == 180 ? nil : angle.truncatingRemainder(dividingBy: 360) }
                s.shadow = sh
            }
        }
        if let v = args["align"] as? String {
            guard let a = CaptionAlign(rawValue: v) else { throw MCPToolError("align is left, center or right.") }
            steps.append { $0.align = a == .center ? nil : a }
        }
        if let v = double(args["x"]) { steps.append { $0.x = v == CaptionStyle.restingAcross($0.alignment) ? nil : v.clamped(to: 0...1) } }
        if let v = args["reveal"] as? Bool { steps.append { $0.reveal = v ? true : nil } }
        return { s in for step in steps { step(&s) } }
    }
}

// MARK: - Delivering, finding, marking, framing, and the rest

extension MCPTools {
    static var moreDefinitions: [[String: Any]] {
        [
            tool("export", "Export", "Exports the cut to a file, in the background (export_status says how it's going, or set wait). Saved in the folder the person last exported to (else beside the project, else Movies); never over an existing file. Not available while making a Magic edit.",
                 ["name": str("File name, without extension (default: the project's)."),
                  "format": ["type": "string", "enum": ["video", "audio"], "description": "An MP4, or a WAV of the sound (default video)."],
                  "shape": ["type": "string", "enum": ["original", "vertical", "square", "portrait"], "description": "original is the sequence's own shape; vertical 9:16, square 1:1 and portrait 4:5 crop it."],
                  "height": ["type": "integer", "description": "Output height in pixels (for vertical, square and portrait: the short side), e.g. 720, 1080, 2160. Default: the sequence's."],
                  "codec": ["type": "string", "enum": ["h264", "hevc"]], "quality": ["type": "string", "enum": ["high", "web"]],
                  "include_audio": ["type": "boolean", "description": "Default true."],
                  "loudness": num("Target loudness in LUFS: -14 for YouTube and social, -16 for podcasts, -23 for broadcast. Peaks are limited to −1 dBTP, as Premiere does; the result says the loudness reached. Leave out to keep the levels."),
                  "range_only": ["type": "boolean", "description": "Just the in/out range (see set_in_out)."],
                  "reframe_x": num("For a crop: which part to keep, 0 (left) to 1 (right). Default 0.5."),
                  "reframe_y": num("For a crop: 0 (top) to 1 (bottom). Default 0.5."),
                  "wait": ["type": "boolean", "description": "Wait until it's done (up to about 4 minutes) instead of returning straight away."]]),
            tool("export_status", "Export status", "Exports started from Tan Cut：探咔 (by anyone): their files and whether they're waiting, running, done or failed.", readOnly: true),
            tool("search_media", "Search media", "Finds library items by what they show (people, places, things: \"beach\", \"dog\", \"car at night\") and/or what's said in them, with the times in each file. Much quicker than looking at or transcribing each one. Seen and heard on this Mac in the background after import, so a new file may not be searchable yet.",
                 ["shows": str("Words for what's in the shot; every word has to match."), "said": str("Words someone says, in order.")], readOnly: true),
            tool("set_marker", "Set marker", "Adds a marker on the timeline, or changes one (give marker_id, from get_project). Use markers when asked to mark moments (beats, highlights, places to cut).",
                 ["marker_id": str("To change an existing marker."), "time": num("Timeline seconds (needed for a new marker)."), "name": str("What to call it."),
                  "color": ["type": "string", "enum": Marker.Tint.allCases.map(\.rawValue)]]),
            tool("delete_markers", "Delete markers", "Removes markers.", ["marker_ids": ["type": "array", "items": ["type": "string"]], "all": ["type": "boolean", "description": "Remove every marker."]]),
            tool("set_in_out", "Set in and out", "The in/out range: what Loop plays and what export can be limited to (range_only).",
                 ["in": num("Timeline seconds."), "out": num("Timeline seconds."), "clear": ["type": "boolean", "description": "Remove the range."]]),
            tool("set_effects", "Hue/saturation, levels, grain, blend mode, mask, green screen and voice isolation",
                 "Effects on a video, photo or solid, and Voice Isolation and the equalizer on sound. voice_isolation (a sound clip, or a video's linked sound): as Final Cut's, keeps the voice and takes out everything else (noise, room, music); amount (0...100, default 100: all of it out); it's made in the background the first time. equalizer (a sound clip, or a video's linked sound): a preset (clearer_voice; background_music for music under talking; fuller; crisper; phone_call; flat), then bass, mid and treble in dB (-12...12) and low_cut (takes out hum, wind and traffic rumble) to adjust it. hue_saturation (video and photos): Photoshop's Hue/Saturation, for all colors (range master) or one range of them. levels (video and photos): black and white points, 0...255. mask: a rectangle on the clip's picture (before set_transform moves and scales it, so it goes with it), corners 100 for fully round (a circle when square), a shadow under it; a rounded mask with a shadow plus a smaller scale makes a picture-in-picture. green_screen: takes the green (or blue) screen out of the picture, showing what's on the tracks below. Give an object to add or change one (leave out what shouldn't change); {\"remove\": true} takes it off.",
                 ["clip_id": str("A video, photo or solid clip's id."),
                  "hue_saturation": ["type": "object", "description": "remove (true takes it off), on (boolean), range (master, reds, yellows, greens, cyans, blues or magentas; default master), hue (degrees, -180...180), saturation (-100...100), lightness (-100...100). Each range keeps its own values."],
                  "levels": ["type": "object", "description": "remove (true takes it off), on (boolean), black (0...254: this and darker becomes black), white (1...255: this and brighter becomes white), midtones (on the same 0...255 scale, between black and white: halfway leaves the midtones, nearer black brightens them, nearer white darkens them; it keeps them in proportion if black or white move after). Give black and white first when changing them too."],
                  "mask": ["type": "object", "description": "remove (true takes it off), on (boolean), x and y (its centre, 0...1 from the top left of the frame), width and height (0...1 of the frame), corners (0...100, 100 fully round), feather (soft edge, points for a 1080-pixel-tall frame, 0...200), shadow (0...100, a soft shadow under it; 0 none)."],
                  "blend": ["type": "object", "description": "How the picture combines with the tracks under it, as a Photoshop layer (video, photos and solids): remove (true takes it off), on (boolean), mode (normal, darken, multiply, color_burn, linear_burn, lighten, screen, color_dodge, add, overlay, soft_light, hard_light, difference, exclusion, hue, saturation, color, luminosity; default screen: for light leaks, flares or dust shot on black use screen or add; for grain or texture plates, overlay or soft_light; to darken with a texture, multiply), opacity (0...100, default 100). The clip goes on a track above what it blends with."],
                  "grain": ["type": "object", "description": "Film grain, as in Photoshop or Lightroom, changing every frame (video, photos and solids): remove (true takes it off), on (boolean), amount (0...100, how strong; default 45, fine cinematic grain; 20 to 30 is subtle, 70 and up heavy), size (0...100, how big the grains are; default 30), roughness (0...100, 0 even as fine film grain, 100 uneven with bigger clumps; default 10), chroma (0...100, how much colour is in it, as colour film's dye clouds; 0 is black-and-white film's grain; default 10)."],
                  "green_screen": ["type": "object", "description": "remove (true takes it off), on (boolean), screen (green or blue), threshold (0...100, how much goes; default 40), feather (0...100, how soft the edge; default 10)."],
                  "voice_isolation": ["type": "object", "description": "remove (true takes it off), on (boolean), amount (0...100: how much of everything but the voice is taken out; default 100)."],
                  "equalizer": ["type": "object", "description": "remove (true takes it off), on (boolean), preset (clearer_voice, background_music, fuller, crisper, phone_call, flat; applied first), bass, mid, treble (dB, -12...12), low_cut (boolean)."]],
                 required: ["clip_id"]),
            tool("set_transform", "Position, scale and zoom", "Moves and scales a video, photo or solid in the frame, for reframing (keeping a subject in a vertical crop, a picture-in-picture). With zoom, it animates over the clip between the full frame and this scale and framing: pushing in on a moment, or following the action in a screen recording. A title's place is set with set_title_style.",
                 ["clip_id": str("A clip's id."), "scale": num("1 fits the frame; 2 is twice as big (0.05...10). With zoom, how far in it goes (default 2)."),
                  "x": num("Offset of its centre across, as a fraction of the frame's width (0 is centred, 0.5 is the right edge)."),
                  "y": num("Offset down, as a fraction of the frame's height (0 is centred, positive is lower)."),
                  "focus_x": num("Instead of x: the point to frame, across the picture (0 left edge, 0.5 centre, 1 right edge). Scaled up, the picture is placed so that point is centred, as near as its edges allow."),
                  "focus_y": num("Instead of y: the point to frame, down the picture (0 top, 0.5 centre, 1 bottom)."),
                  "zoom": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate: in (zoom_from/full frame to this framing), in_out (in, hold, back out at the end), out (from this framing back to zoom_from/full frame), or off (stay at this framing)."],
                  "zoom_from": num("Starting scale when animating zoom (default 1.0, full frame)."),
                  "zoom_seconds": num("How long each move takes (default a quarter of the clip, 0.5 to 2 seconds)."),
                  "zoom_start": num("Seconds into the clip when the move starts: for in and in_out, when it starts moving in (default 0); for out, when it starts moving out (default so it ends with the clip)."),
                  "zoom_smooth": ["type": "boolean", "description": "Eased in and out (the default), or false for an even pace."],
                  "x_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate X (pan): in (x_from to x), in_out (move and back), out (x back to x_from), or off."],
                  "x_from": num("Starting X offset when animating X (same units as x; default 0). Passing x_from without x_move enables a full-clip linear/eased pan."),
                  "from_focus_x": num("Instead of x_from: starting focus point across the picture (0 left, 0.5 centre, 1 right)."),
                  "x_seconds": num("Duration of the X move in seconds (defaults to the full clip when x_from is given, or a quarter of the clip)."),
                  "x_start": num("Seconds into the clip when the X move starts."),
                  "x_smooth": ["type": "boolean", "description": "Eased X move (default true), or false for constant-speed linear pan."],
                  "y_move": ["type": "string", "enum": ["in", "in_out", "out", "off"], "description": "Animate Y (tilt): in (y_from to y), in_out (move and back), out (y back to y_from), or off."],
                  "y_from": num("Starting Y offset when animating Y (same units as y; default 0). Passing y_from without y_move enables a full-clip pan/tilt."),
                  "from_focus_y": num("Instead of y_from: starting focus point down the picture (0 top, 0.5 centre, 1 bottom)."),
                  "y_seconds": num("Duration of the Y move in seconds."),
                  "y_start": num("Seconds into the clip when the Y move starts."),
                  "y_smooth": ["type": "boolean", "description": "Eased Y move (default true), or false for constant-speed linear motion."],
                  "reset": ["type": "boolean", "description": "Back to fitted and centred, with no zoom or position animation."]],
                 required: ["clip_id"]),
            tool("set_title_style", "Title style", "A title's words and look, or several titles' at once (one undo step). Leave out what shouldn't change.",
                 ["clip_id": str("A title clip's id."), "clip_ids": ["type": "array", "items": ["type": "string"], "description": "Several title clips' ids, to style alike (instead of clip_id)."],
                  "text": str("The words (each title given gets them)."), "font": str("A font family installed on this Mac, or \"System\"."),
                  "size": num("Points, for a 1080-pixel-tall frame (12...600; default 110)."), "bold": ["type": "boolean"],
                  "color": str("Hex, like #FFFFFF."), "x": num("Its centre across, 0 (left) to 1 (right)."), "y": num("Its centre down, 0 (top) to 1 (bottom)."),
                  "outline": ["type": "boolean", "description": "An outline round the letters, on or off."],
                  "outline_color": str("Hex, like #000000 (turns the outline on)."),
                  "outline_width": num("Points, for a 1080-pixel-tall frame (1...40; default 6; turns the outline on)."),
                  "shadow": ["type": "boolean", "description": "A soft drop shadow, on or off (helps light text over bright footage)."],
                  "shadow_color": str("Hex (default #000000; turns the shadow on)."),
                  "shadow_opacity": num("0...1 (default 0.6; turns the shadow on)."),
                  "shadow_blur": num("Softness in points, for a 1080-pixel-tall frame (0...60; default 14; turns the shadow on)."),
                  "shadow_spread": num("Shadow edge spread in points, -20...20. Negative contracts the edge, positive expands it."),
                  "shadow_distance": num("How far it falls, in points for a 1080-pixel-tall frame (0...60; default 5; turns the shadow on)."),
                  "shadow_angle": num("Which way it falls, degrees clockwise from straight up: 90 right, 180 down (default 180; turns the shadow on)."),
                  "tracking": num("Space between letters, as a percentage of the size, on top of the font's kerning (-50...100; 0 is the font's own).")]),
            tool("freeze_frame", "Freeze frame", "Holds one frame of a video clip: the clip is cut there, the held frame goes in, and what follows on its tracks moves along to make room.",
                 ["clip_id": str("A video clip's id."), "at": num("Timeline time inside the clip (default: its middle)."), "seconds": num("How long to hold (default 2).")],
                 required: ["clip_id"]),
            tool("reverse_clip", "Reverse", "Plays a clip (and its linked sound) backwards; again plays it forwards.", ["clip_id": str("A clip's id.")], required: ["clip_id"]),
            tool("detach_audio", "Detach audio", "Unlinks a video from its sound, so each can be moved, trimmed or deleted on its own.", ["clip_id": str("The video's or its sound's id.")], required: ["clip_id"]),
            tool("duplicate_clip", "Duplicate clip", "Copies a clip (and anything linked to it) to another time.",
                 ["clip_id": str("A clip's id."), "start": num("Where the copy starts (default: straight after the clip).")], required: ["clip_id"]),
            tool("set_track", "Set track", "A track's label, switches and level.",
                 ["track": str("V1, V2… or A1, A2…"), "label": str("The track's label, shown in its header next to V1/A1 (empty clears it)."),
                  "hidden": ["type": "boolean", "description": "Video tracks."], "muted": ["type": "boolean", "description": "Audio tracks."],
                  "solo": ["type": "boolean", "description": "Audio tracks."], "locked": ["type": "boolean"], "gain_db": num("Audio tracks, -60...12.")],
                 required: ["track"]),
            tool("add_solid", "Add solid", "Adds a solid color (a background, a flash, a color card).",
                 ["color": str("Hex, like #000000 (default black)."), "start": num("Default 0."), "duration": num("Default 3."), "track": str("A video track (default: one that's free there).")]),
            tool("set_solid_color", "Solid color", "Changes a solid's color.", ["clip_id": str("A solid's id."), "color": str("Hex, like #1A1A1A.")], required: ["clip_id", "color"]),
        ]
    }

    static func hex(_ c: RGBA) -> String {
        String(format: "#%02X%02X%02X", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }

    private static func colorArg(_ v: Any?) throws -> RGBA? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
        let h = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard h.count == 6, let n = UInt32(h, radix: 16) else { throw MCPToolError("Colors are hex, like #FF4A1C.") }
        return RGBA(r: Double(n >> 16 & 255) / 255, g: Double(n >> 8 & 255) / 255, b: Double(n & 255) / 255, a: 1)
    }

    private static func double(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }

    /// The tools above; nil for a name that isn't one of them.
    static func callMore(_ name: String, _ args: [String: Any], model: EditorModel, who: String, draft: MCPDraft?) async throws -> [[String: Any]]? {
        func now() -> Project { draft?.project ?? model.project }
        func text(_ s: String) -> [[String: Any]] { [["type": "text", "text": s]] }
        func json(_ v: Any) -> [[String: Any]] {
            let d = (try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys])) ?? Data()
            return text(String(data: d, encoding: .utf8) ?? "{}")
        }
        let p = now()

        switch name {
        case "export":
            if draft != nil { throw MCPToolError("export isn't available while making a Magic edit; the person can export it when it's done.") }
            model.commitLive()
            let q = model.project
            guard !q.clips.isEmpty else { throw MCPToolError("The timeline is empty.") }
            var s = ExportSettings()
            if (args["format"] as? String) == "audio" { s.format = .wav }
            if let shape = args["shape"] as? String {
                guard let v = ExportSettings.Shape(rawValue: shape) else { throw MCPToolError("shape is original, vertical, square or portrait.") }
                s.shape = v
            }
            if let h = args["height"] as? Int {
                guard (144...4320).contains(h) else { throw MCPToolError("height is 144…4320.") }
                s.height = h
            }
            if (args["codec"] as? String) == "hevc" { s.codec = .hevc }
            if (args["quality"] as? String) == "web" { s.quality = .web }
            if let a = args["include_audio"] as? Bool { s.includeAudio = a }
            if let l = double(args["loudness"]) {
                guard (-40...(-5)).contains(l) else { throw MCPToolError("loudness is a LUFS target, -40…-5 (like -14).") }
                s.loudness = l
            }
            if args["range_only"] as? Bool == true {
                guard q.playRange != nil else { throw MCPToolError("There's no in/out range; set_in_out sets one.") }
                s.rangeOnly = true
            }
            s.reframe = CGPoint(x: (double(args["reframe_x"]) ?? 0.5).clamped(to: 0...1), y: (double(args["reframe_y"]) ?? 0.5).clamped(to: 0...1))
            if s.format == .wav, !q.clips.contains(where: { $0.kind == .audio }) { throw MCPToolError("There's no sound on the timeline.") }
            // Where the person last exported to, else beside the project, else Movies.
            let fm = FileManager.default
            var isDir: ObjCBool = false
            let folder: URL = {
                if let d = q.exportDir, fm.fileExists(atPath: d, isDirectory: &isDir), isDir.boolValue { return URL(fileURLWithPath: d) }
                if let f = model.fileURL?.deletingLastPathComponent() { return f }
                return fm.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            }()
            var base = ((args["name"] as? String) ?? q.exportName ?? model.title).trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if base.isEmpty { base = model.title }
            var url = folder.appendingPathComponent(base + "." + s.fileExtension)
            var n = 2
            while fm.fileExists(atPath: url.path) || model.exports.items.contains(where: { $0.url == url }) {
                url = folder.appendingPathComponent("\(base) \(n).\(s.fileExtension)")
                n += 1
            }
            model.exports.add(project: q, media: model.media, settings: s, url: url)
            let size = s.renderSize(for: s.output(q))
            var out: [String: Any] = ["file": url.path, "size": s.format == .wav ? "audio" : "\(Int(size.width))×\(Int(size.height))",
                                      "status": "started"]
            if args["wait"] as? Bool == true {
                let started = Date()
                while Date().timeIntervalSince(started) < 240 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let item = model.exports.items.first(where: { $0.url == url }) else { break }
                    switch item.status {
                    case .done:
                        out["status"] = "done"
                        if let r = item.reached { out.merge(Self.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                        return json(out)
                    case .failed(let why): throw MCPToolError("The export failed: \(why)")
                    case .cancelled: out["status"] = "cancelled"; return json(out)
                    default: continue
                    }
                }
                out["status"] = "still exporting; export_status says when it's done"
            }
            return json(out)

        case "export_status":
            let items = model.exports.items.map { item -> [String: Any] in
                let status: String = switch item.status {
                case .waiting: "waiting"
                case .running: "running"
                case .done: "done"
                case .failed(let why): "failed: \(why)"
                case .cancelled: "cancelled"
                }
                var d: [String: Any] = ["file": item.url.path, "status": status]
                if let r = item.reached { d.merge(Self.loudnessJSON(r, target: item.settings.loudness)) { $1 } }
                if item.status == .running { d["progress"] = NSDecimalNumber(string: String(format: "%.2f", model.exports.progress)) }
                return d
            }
            if items.isEmpty { return json(["exports": [Any](), "note": "Nothing exporting, and nothing finished recently."] as [String: Any]) }
            return json(["exports": items] as [String: Any])

        case "search_media":
            let shows = (args["shows"] as? String)?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
            let said = (args["said"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !shows.isEmpty || !said.isEmpty else { throw MCPToolError("Give shows and/or said.") }
            let words = shows.split(separator: " ").map(String.init).filter { !["a", "an", "the", "of", "in", "on", "at", "with"].contains($0) }
            var found: [[String: Any]] = []
            var unseen = 0, unheard = 0
            for a in p.assets {
                var hit: [String: Any] = ["asset_id": a.id.uuidString, "name": a.name]
                if !words.isEmpty {
                    let tags = model.media.sceneTags(a.id)
                    if tags == nil, a.kind != .audio { unseen += 1 }
                    guard words.allSatisfy({ w in a.name.lowercased().contains(w) || tags?.shows(w) == true }) else { continue }
                    let matched = words.flatMap { tags?.matching($0) ?? [] }
                    if !matched.isEmpty {
                        hit["shows"] = matched.map { ["tag": $0.name, "times": $0.times.prefix(8).map { round3($0) }] as [String: Any] }
                    }
                }
                if !said.isEmpty {
                    guard a.kind != .image else { continue }
                    guard let t = model.media.transcript(a.id,audioStreamID:a.audioStreamID) else { unheard += 1; continue }
                    let places = t.occurrences(said)
                    guard !places.isEmpty else { continue }
                    hit["said"] = places.prefix(10).map { ["start": round3($0.start), "end": round3($0.end), "words": $0.context] as [String: Any] }
                }
                found.append(hit)
            }
            var out: [String: Any] = ["found": found, "times": "Seconds in each file, like source_start."]
            var notes: [String] = []
            if unseen > 0 { notes.append("\(unseen) item\(unseen == 1 ? " hasn't" : "s haven't") been looked through yet") }
            if unheard > 0 { notes.append("\(unheard) haven't been heard yet (get_transcript hears one now)") }
            if !notes.isEmpty { out["note"] = notes.joined(separator: "; ") + "." }
            return json(out)

        case "set_marker":
            let tint = try (args["color"] as? String).map { c -> Marker.Tint in
                guard let t = Marker.Tint(rawValue: c) else { throw MCPToolError("color is " + Marker.Tint.allCases.map(\.rawValue).joined(separator: ", ") + ".") }
                return t
            }
            let time = double(args["time"]).map { p.snapFrame(max(0, $0)) }
            let label = args["name"] as? String
            var id = UUID()
            if let s = args["marker_id"] as? String {
                guard let m = p.markerList.first(where: { $0.id.uuidString == s.uppercased() }) else { throw MCPToolError("No marker \(s); get_project lists them.") }
                id = m.id
                try await perform([.change(nil, "Marker") { q in
                    guard let i = q.markers?.firstIndex(where: { $0.id == m.id }) else { return }
                    if let time { q.markers![i].time = time }
                    if let label { q.markers![i].name = label }
                    if let tint { q.markers![i].tint = tint }
                }], model, who, draft)
            } else {
                guard let time else { throw MCPToolError("time is needed for a new marker.") }
                let m = Marker(id: id, time: time, name: label ?? "Marker \((p.markers?.count ?? 0) + 1)", tint: tint ?? .yellow)
                try await perform([.change(nil, "Marker") { q in q.markers = (q.markers ?? []) + [m] }], model, who, draft)
            }
            guard let m = now().markerList.first(where: { $0.id == id }) else { throw MCPToolError("The marker didn't stick.") }
            return json(["id": m.id.uuidString, "time": round3(m.time), "name": m.name, "color": m.tint.rawValue])

        case "delete_markers":
            let ids: Set<UUID> = args["all"] as? Bool == true ? Set(p.markerList.map(\.id))
                : Set(((args["marker_ids"] as? [String]) ?? []).compactMap { UUID(uuidString: $0) })
            guard !ids.isEmpty else { throw MCPToolError("Give marker_ids, or all: true.") }
            try await perform([.change(nil, "Markers") { q in
                q.markers?.removeAll { ids.contains($0.id) }
                if q.markers?.isEmpty == true { q.markers = nil }
            }], model, who, draft)
            return text("\(now().markerList.count) marker\(now().markerList.count == 1 ? "" : "s") left.")

        case "set_in_out":
            if args["clear"] as? Bool == true {
                try await perform([.change(nil, "Clear in/out") { q in q.inPoint = nil; q.outPoint = nil }], model, who, draft)
                return text("No in/out range.")
            }
            let i = double(args["in"]).map { p.snapFrame(max(0, $0)) }
            let o = double(args["out"]).map { p.snapFrame(max(0, $0)) }
            guard i != nil || o != nil else { throw MCPToolError("Give in and/or out, or clear: true.") }
            if let i, let o, o <= i { throw MCPToolError("out has to be after in.") }
            try await perform([.change(nil, "In/out") { q in
                if let i { q.inPoint = i; if let out = q.outPoint, out <= i { q.outPoint = nil } }
                if let o { q.outPoint = o; if let inn = q.inPoint, inn >= o { q.inPoint = nil } }
            }], model, who, draft)
            let r = now().playRange
            return json(["in": r.map { round3($0.start) } ?? NSNull(), "out": r.map { round3($0.end) } ?? NSNull()])

        case "set_effects":
            let c = try clipArg(args, p)
            func removes(_ v: Any?) -> Bool { v as? Bool == false || (v as? [String: Any])?["remove"] as? Bool == true }
            // Voice Isolation goes on the sound: this clip if it's sound, else the sound linked to it.
            var enhanceEdits: [MagicEdit] = []
            if args["voice_isolation"] != nil {
                let sounds = c.kind == .audio ? [c] : p.clips.filter { $0.kind == .audio && $0.linkID != nil && $0.linkID == c.linkID }
                guard !sounds.isEmpty else { throw MCPToolError("\(p.name(of: c)) has no sound to enhance.") }
                for snd in sounds {
                    var e: VoiceIsolation? = snd.voiceIsolation
                    if removes(args["voice_isolation"]) { e = nil } else if let o = args["voice_isolation"] as? [String: Any] {
                        var v = e ?? VoiceIsolation()
                        v.on = o["on"] as? Bool ?? true
                        if let x = double(o["amount"]) { v.amount = x.clamped(to: 0...100) }
                        e = v
                    }
                    let value = e
                    enhanceEdits.append(.change(snd.id, "Voice Isolation") { q in if let i = q.index(of: snd.id) { q.clips[i].voiceIsolation = value } })
                }
            }
            if args["equalizer"] != nil {
                let sounds = c.kind == .audio ? [c] : p.clips.filter { $0.kind == .audio && $0.linkID != nil && $0.linkID == c.linkID }
                guard !sounds.isEmpty else { throw MCPToolError("\(p.name(of: c)) has no sound to equalize.") }
                let o = args["equalizer"] as? [String: Any] ?? [:]
                let preset = try (o["preset"] as? String).map { key in
                    guard key == "flat" || Equalizer.Preset.allCases.contains(where: { $0.key == key }) else {
                        throw MCPToolError("preset is one of flat, \(Equalizer.Preset.allCases.map(\.key).joined(separator: ", ")).")
                    }
                    return Equalizer.Preset.allCases.first { $0.key == key }?.equalizer ?? Equalizer()
                }
                for snd in sounds {
                    var e: Equalizer?
                    if !removes(args["equalizer"]) {
                        var v = preset ?? snd.eq ?? Equalizer()
                        v.on = o["on"] as? Bool ?? true
                        if let x = double(o["bass"]) { v.bass = x.clamped(to: Equalizer.dbRange) }
                        if let x = double(o["mid"]) { v.mid = x.clamped(to: Equalizer.dbRange) }
                        if let x = double(o["treble"]) { v.treble = x.clamped(to: Equalizer.dbRange) }
                        if let x = o["low_cut"] as? Bool { v.cutRumble = x }
                        e = v
                    }
                    let value = e
                    enhanceEdits.append(.change(snd.id, "Equalizer") { q in if let i = q.index(of: snd.id) { q.clips[i].eq = value } })
                }
            }
            if c.kind == .audio {
                guard !enhanceEdits.isEmpty else { throw MCPToolError("Sound takes voice_isolation and equalizer; the other effects are for pictures.") }
                try await perform(enhanceEdits, model, who, draft)
                return json(clipsJSON([c.id], now()))
            }
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles have their own outline and shadow: set_title_style." : "Sound has no picture.") }
            var mask = c.mask, key = c.greenScreen, shadow = c.dropShadow, grain = c.grain, blend = c.blend
            if removes(args["blend"]) { blend = nil } else if let o = args["blend"] as? [String: Any] {
                var b = blend ?? ClipBlend()
                b.on = o["on"] as? Bool ?? true
                if let name = o["mode"] as? String {
                    guard let m = BlendMode(key: name) else {
                        throw MCPToolError("No blend mode \(name). One of: \(BlendMode.allCases.map(\.key).joined(separator: ", ")).")
                    }
                    b.mode = m
                }
                if let v = double(o["opacity"]) { b.opacity = v.clamped(to: 0...100) }
                blend = b
            }
            if removes(args["grain"]) { grain = nil } else if let o = args["grain"] as? [String: Any] {
                var g = grain ?? FilmGrain()
                g.on = o["on"] as? Bool ?? true
                if let v = double(o["amount"]) { g.amount = v.clamped(to: 0...100) }
                if let v = double(o["size"]) { g.size = v.clamped(to: 0...100) }
                if let v = double(o["roughness"]) { g.roughness = v.clamped(to: 0...100) }
                if let v = double(o["chroma"]) { g.chroma = v.clamped(to: 0...100) }
                grain = g
            }
            if removes(args["mask"]) { mask = nil } else if let o = args["mask"] as? [String: Any] {
                var m = mask ?? ClipMask()
                m.on = o["on"] as? Bool ?? true
                if let v = double(o["x"]) { m.x = v.clamped(to: -1...2) }
                if let v = double(o["y"]) { m.y = v.clamped(to: -1...2) }
                if let v = double(o["width"]) { m.width = v.clamped(to: 0.02...2) }
                if let v = double(o["height"]) { m.height = v.clamped(to: 0.02...2) }
                if let v = double(o["feather"]) { m.feather = v.clamped(to: 0...200) }
                if let v = double(o["corners"]) { m.corners = v.clamped(to: 0...100) }
                if let v = double(o["shadow"]) { m.shadow = v.clamped(to: 0...100) }
                mask = m
            }
            if removes(args["green_screen"]) { key = nil } else if let o = args["green_screen"] as? [String: Any] {
                guard c.kind != .solid else { throw MCPToolError("A solid has no screen to take out.") }
                var k = key ?? ChromaKey()
                k.on = o["on"] as? Bool ?? true
                if let s = o["screen"] as? String { k.blue = s == "blue" }
                if let v = double(o["threshold"]) { k.threshold = v.clamped(to: 0...100) }
                if let v = double(o["feather"]) { k.feather = v.clamped(to: 0...100) }
                key = k
            }
            var hueSat = c.hueSaturation, levels = c.levels
            let footage = c.kind == .video || c.kind == .image
            if removes(args["hue_saturation"]) { hueSat = nil } else if let o = args["hue_saturation"] as? [String: Any] {
                guard footage else { throw MCPToolError("Hue/Saturation is for video and photos.") }
                var v = hueSat ?? HueSaturation()
                v.on = o["on"] as? Bool ?? true
                let range = (o["range"] as? String).flatMap { HueSaturation.Range(rawValue: $0.lowercased()) } ?? .master
                var sh = v.shift(range)
                if let x = double(o["hue"]) { sh.hue = x.clamped(to: -180...180) }
                if let x = double(o["saturation"]) { sh.saturation = x.clamped(to: -100...100) }
                if let x = double(o["lightness"]) { sh.lightness = x.clamped(to: -100...100) }
                v.shifts[range] = sh.isZero ? nil : sh
                hueSat = v
            }
            if removes(args["levels"]) { levels = nil } else if let o = args["levels"] as? [String: Any] {
                guard footage else { throw MCPToolError("Levels is for video and photos.") }
                var v = levels ?? LevelsAdjust()
                v.on = o["on"] as? Bool ?? true
                if let x = double(o["black"]) { v.black = x.clamped(to: 0...254) }
                if let x = double(o["white"]) { v.white = x.clamped(to: 1...255) }
                if let x = double(o["midtones"]) { v.midtones = v.midtones(at: x) }
                if v.white <= v.black { v.white = min(255, v.black + 1) }
                levels = v
            }
            let (m, k, s, hs, lv, gr, bl) = (mask, key, shadow, hueSat, levels, grain, blend)
            try await perform([.change(c.id, "Effects") { q in
                guard let i = q.index(of: c.id) else { return }
                q.clips[i].mask = m
                q.clips[i].greenScreen = k
                q.clips[i].dropShadow = s
                q.clips[i].hueSaturation = hs
                q.clips[i].levels = lv
                q.clips[i].grain = gr
                q.clips[i].blend = bl
            }] + enhanceEdits, model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_transform":
            let c = try clipArg(args, p)
            guard c.isTransformable else { throw MCPToolError(c.kind == .text ? "Titles are placed with set_title_style." : "Sound has no picture to move.") }
            var tf = args["reset"] as? Bool == true ? ClipTransform() : (c.transform ?? ClipTransform())
            if let s = double(args["scale"]) { tf.scale = s.clamped(to: ClipTransform.scaleRange) }
            if let x = double(args["x"]) { tf.x = x.clamped(to: -5...5) }
            if let y = double(args["y"]) { tf.y = y.clamped(to: -5...5) }
            // Zoom: from the full frame to this framing over the clip (as the Scale field's zoom button).
            if let z = args["zoom"] as? String {
                switch z {
                case "off":
                    tf.zoom = nil
                case "in", "in_out", "out":
                    let mode: ZoomMove.Mode = z == "in" ? .zoomIn : z == "out" ? .zoomOut : .inOut
                    let length = c.duration
                    if double(args["scale"]) == nil, tf.scale <= 1.01 { tf.scale = 2 }
                    var move = ZoomMove.starter(mode, length: length)
                    let m = double(args["zoom_seconds"]).map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) }
                        ?? (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                    let start = double(args["zoom_start"])
                    switch mode {
                    case .zoomIn:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = length; move.p4 = length
                    case .zoomOut:
                        move.p1 = 0; move.p2 = 0; move.p3 = start ?? (length - m); move.p4 = move.p3 + m
                    case .inOut:
                        move.p1 = start ?? 0; move.p2 = move.p1 + m; move.p3 = max(move.p2, length - m); move.p4 = length
                    }
                    if let smooth = args["zoom_smooth"] as? Bool { move.smooth = smooth }
                    if let from = double(args["zoom_from"]) {
                        let clamped = from.clamped(to: ClipTransform.scaleRange)
                        move.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                    }
                    move.fit(length: length)
                    tf.zoom = move
                default:
                    throw MCPToolError("zoom is in, in_out, out or off.")
                }
            } else {
                if let smooth = args["zoom_smooth"] as? Bool { tf.zoom?.smooth = smooth }
                if let from = double(args["zoom_from"]) {
                    let clamped = from.clamped(to: ClipTransform.scaleRange)
                    tf.zoom?.from = abs(clamped - 1) < 1e-4 ? nil : clamped
                }
            }
            // A point to frame: the picture is moved so that point is centred (kept within its edges when it fills).
            if let fx = double(args["focus_x"]) { tf.x = (-(fx.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: -5...5) }
            if let fy = double(args["focus_y"]) { tf.y = (-(fy.clamped(to: 0...1) - 0.5) * tf.scale).clamped(to: -5...5) }

            // Animated X and Y position moves (pan / tilt / dolly).
            func parseAxisMove(prefix: String, focusKey: String, existing: AxisMove?) throws -> AxisMove? {
                let explicitMode = args["\(prefix)_move"] as? String
                let fromRaw = double(args["\(prefix)_from"])
                let fromFocus = double(args[focusKey]).map { (-(($0.clamped(to: 0...1)) - 0.5) * tf.scale).clamped(to: -5...5) }
                let fromVal = (fromFocus ?? fromRaw)?.clamped(to: -5...5)
                let smoothArg = args["\(prefix)_smooth"] as? Bool
                let secArg = double(args["\(prefix)_seconds"])
                let startArg = double(args["\(prefix)_start"])
                let modeStr = explicitMode ?? (fromVal != nil && existing == nil ? "in" : nil)
                if let mStr = modeStr {
                    switch mStr {
                    case "off":
                        return nil
                    case "in", "in_out", "out":
                        let mode: ZoomMove.Mode = mStr == "in" ? .zoomIn : mStr == "out" ? .zoomOut : .inOut
                        let length = c.duration
                        let from = fromVal ?? existing?.from ?? 0
                        var move = AxisMove.starter(mode, from: from, length: length)
                        // Full-clip pan by default when starting from explicit `from` in `in` mode without `*_seconds`.
                        let defaultSpan = (explicitMode == nil && mode == .zoomIn) ? length : (move.p2 - move.p1 > 0 ? move.p2 - move.p1 : move.p4 - move.p3)
                        let span = secArg.map { min(max($0, 0.05), mode == .inOut ? length / 2 : length) } ?? defaultSpan
                        switch mode {
                        case .zoomIn:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = length; move.p4 = length
                        case .zoomOut:
                            move.p1 = 0; move.p2 = 0; move.p3 = startArg ?? (length - span); move.p4 = move.p3 + span
                        case .inOut:
                            move.p1 = startArg ?? 0; move.p2 = move.p1 + span; move.p3 = max(move.p2, length - span); move.p4 = length
                        }
                        move.smooth = smoothArg ?? existing?.smooth ?? true
                        move.fit(length: length)
                        return move
                    default:
                        throw MCPToolError("\(prefix)_move is in, in_out, out or off.")
                    }
                }
                guard var cur = existing else { return nil }
                if let fromVal { cur.from = fromVal }
                if let smoothArg { cur.smooth = smoothArg }
                if secArg != nil || startArg != nil {
                    let length = c.duration
                    let span = secArg.map { min(max($0, 0.05), cur.mode == .inOut ? length / 2 : length) }
                        ?? (cur.mode == .zoomOut ? cur.p4 - cur.p3 : cur.p2 - cur.p1)
                    switch cur.mode {
                    case .zoomIn:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = length; cur.p4 = length
                    case .zoomOut:
                        cur.p1 = 0; cur.p2 = 0; cur.p3 = startArg ?? (length - span); cur.p4 = cur.p3 + span
                    case .inOut:
                        cur.p1 = startArg ?? cur.p1; cur.p2 = cur.p1 + span; cur.p3 = max(cur.p2, length - span); cur.p4 = length
                    }
                    cur.fit(length: length)
                }
                return cur
            }
            tf.xMove = try parseAxisMove(prefix: "x", focusKey: "from_focus_x", existing: tf.xMove)
            tf.yMove = try parseAxisMove(prefix: "y", focusKey: "from_focus_y", existing: tf.yMove)
            tf.clampOffsets()
            let set = tf
            try await perform([.change(c.id, "Transform") { q in if let i = q.index(of: c.id) { q.clips[i].transform = set.isIdentity ? nil : set } }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        case "set_title_style":
            // One title (clip_id) or several (clip_ids), restyled as one undo step.
            let raw = (args["clip_ids"] as? [String]).flatMap { $0.isEmpty ? nil : $0 } ?? (args["clip_id"] as? String).map { [$0] } ?? []
            guard !raw.isEmpty else { throw MCPToolError("clip_id or clip_ids is needed (see get_project).") }
            var ids: [UUID] = []
            for s in raw {
                guard let id = UUID(uuidString: s), let c = p.clip(id) else { throw MCPToolError("No clip with id \(s). get_project has them.") }
                guard c.kind == .text else { throw MCPToolError("\(p.name(of: c)) isn't a title.") }
                guard !p.isLocked(c.trackID) else { throw MCPToolError("\(p.name(of: c)) is on a locked track.") }
                if !ids.contains(id) { ids.append(id) }
            }
            var font: String?
            if let f = (args["font"] as? String)?.trimmingCharacters(in: .whitespaces) {
                if f.lowercased() == "system" || f.isEmpty {
                    font = ""
                } else {
                    guard let family = NSFontManager.shared.availableFontFamilies.first(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) else {
                        throw MCPToolError("\(f) isn't installed on this Mac. Try System, Helvetica Neue, Futura, Avenir Next, Georgia or Didot.")
                    }
                    font = family
                }
            }
            let color = try colorArg(args["color"])
            let words = args["text"] as? String
            let size = double(args["size"]).map { $0.clamped(to: 12...600) }
            let bold = args["bold"] as? Bool
            let x = double(args["x"]).map { $0.clamped(to: 0...1) }, y = double(args["y"]).map { $0.clamped(to: 0...1) }
            let outlineOn = args["outline"] as? Bool, outlineColor = try colorArg(args["outline_color"])
            let outlineWidth = double(args["outline_width"]).map { $0.clamped(to: 1...40) }
            let shadowOn = args["shadow"] as? Bool, shadowColor = try colorArg(args["shadow_color"])
            let shadowOpacity = double(args["shadow_opacity"]).map { $0.clamped(to: 0...1) }
            let shadowBlur = double(args["shadow_blur"]).map { $0.clamped(to: 0...60) }
            let shadowSpread = double(args["shadow_spread"]).map { $0.clamped(to: -20...20) }
            let shadowDistance = double(args["shadow_distance"]).map { $0.clamped(to: 0...60) }
            let shadowAngle = double(args["shadow_angle"]).map { a -> Double in let r = a.truncatingRemainder(dividingBy: 360); return r < 0 ? r + 360 : r }
            let tracking = double(args["tracking"]).map { $0.clamped(to: -50...100) }
            let outlineSet = outlineOn != nil || outlineColor != nil || outlineWidth != nil
            let shadowSet = shadowOn != nil || shadowColor != nil || shadowOpacity != nil || shadowBlur != nil || shadowSpread != nil || shadowDistance != nil || shadowAngle != nil
            guard font != nil || color != nil || words != nil || size != nil || bold != nil || x != nil || y != nil || tracking != nil || outlineSet || shadowSet else {
                throw MCPToolError("Give at least one of text, font, size, bold, color, x, y, tracking, outline…, shadow….")
            }
            func restyle(_ q: inout Project, _ id: UUID) {
                guard let i = q.index(of: id) else { return }
                if let font { q.clips[i].text.fontName = font }
                if let color { q.clips[i].text.color = color }
                if let size { q.clips[i].text.size = size }
                if let bold { q.clips[i].text.bold = bold }
                if let x { q.clips[i].text.x = x }
                if let y { q.clips[i].text.y = y }
                if let tracking { q.clips[i].text.tracking = tracking == 0 ? nil : tracking }
                if outlineSet {
                    var o = q.clips[i].text.outline ?? TextOutline()
                    o.on = outlineOn ?? true
                    if let outlineColor { o.color = outlineColor }
                    if let outlineWidth { o.width = outlineWidth }
                    q.clips[i].text.outline = o
                }
                if shadowSet {
                    var s = q.clips[i].text.shadow ?? TextShadow()
                    s.on = shadowOn ?? true
                    if let shadowColor { s.color = shadowColor }
                    if let shadowOpacity { s.opacity = shadowOpacity }
                    if let shadowBlur { s.blur = shadowBlur }
                    if let shadowSpread { s.spread = shadowSpread }
                    if let shadowDistance { s.distance = shadowDistance }
                    if let shadowAngle { s.angle = shadowAngle == 180 ? nil : shadowAngle }
                    q.clips[i].text.shadow = s
                }
            }
            var edits: [MagicEdit] = []
            for id in ids {
                if let words { edits.append(.type(id, words)) }
                edits.append(.change(id, "Title style") { restyle(&$0, id) })
            }
            try await perform(edits, model, who, draft)
            return json(clipsJSON(ids, now()))

        case "freeze_frame":
            let c = try clipArg(args, p)
            guard c.kind == .video, !c.isFreeze else { throw MCPToolError("Freeze frames are made from a video clip.") }
            let t = p.snapFrame(double(args["at"]) ?? (c.start + c.duration / 2))
            guard t > c.start, t < c.end else { throw MCPToolError("at has to be inside the clip (\(round3(c.start))…\(round3(c.end))).") }
            let hold = max(1 / p.fps, double(args["seconds"]) ?? 2)
            var source = c.sourceTime(at: t)
            if c.playsBackwards, let length = p.asset(c.assetID)?.duration { source = max(0, length - source - 0.001) }
            let made = UUID()
            try await perform([.change(c.id, "Freeze") { q in
                let group = q.linked([c.id])
                _ = q.split(ids: group, at: t)
                let tracks = Set(q.clips.filter { group.contains($0.id) }.map(\.trackID))
                var shifting = Set(q.clips.filter { tracks.contains($0.trackID) && $0.start >= t - 1e-6 }.map(\.id))
                shifting = q.unlocked(q.linked(shifting))
                for i in q.clips.indices where shifting.contains(q.clips[i].id) { q.clips[i].start += hold }
                var f = Clip(trackID: c.trackID, kind: .video, assetID: c.assetID, start: t, duration: hold, sourceStart: source)
                f.id = made
                f.freeze = true
                f.grade = c.grade
                f.transform = c.transform
                q.clips.append(f)
                q.resolveOverlaps(keeping: shifting.union([f.id]))
            }], model, who, draft)
            return json(clipsJSON([made], now()))

        case "reverse_clip":
            let c = try clipArg(args, p)
            guard c.playsSource, c.reversedFrom == nil else { throw MCPToolError("Only video and sound from a file can be reversed.") }
            let group = p.unlocked(p.linked([c.id]))
            let backwards = !c.playsBackwards
            for m in p.clips where group.contains(m.id) && m.kind == .audio && backwards {
                if let id = m.assetID { model.media.prepareReversedAudio(id) }
            }
            try await perform([.change(c.id, backwards ? "Reverse" : "Forwards") { q in
                for i in q.clips.indices where group.contains(q.clips[i].id) && q.clips[i].playsSource && q.clips[i].reversedFrom == nil {
                    guard let length = q.asset(q.clips[i].assetID)?.duration else { continue }
                    let m = q.clips[i]
                    q.clips[i].sourceStart = max(0, length - (m.sourceStart + m.sourceLength))
                    q.clips[i].ramp = m.ramp?.mirrored(length: length)
                    q.clips[i].reversed = backwards ? true : nil
                }
            }], model, who, draft)
            return json(clipsJSON(Array(group), now()))

        case "detach_audio":
            let c = try clipArg(args, p)
            guard c.linkID != nil else { throw MCPToolError("That clip isn't linked to anything.") }
            let group = p.linked([c.id])
            try await perform([.change(c.id, "Detach") { q in q.unlink(ids: group) }], model, who, draft)
            return json(clipsJSON(Array(group), now()))

        case "duplicate_clip":
            let c = try clipArg(args, p)
            let group = p.clips.filter { p.linked([c.id]).contains($0.id) }
            let t0 = group.map(\.start).min() ?? c.start
            let at = p.snapFrame(max(0, double(args["start"]) ?? (group.map(\.end).max() ?? c.end)))
            var links: [UUID: UUID] = [:]
            let copies = group.map { original -> Clip in
                var n = original
                n.id = UUID()
                if let l = n.linkID { if links[l] == nil { links[l] = UUID() }; n.linkID = links[l] }
                n.start = at + (original.start - t0)
                return n
            }
            try await perform([.place(copies, asset: c.assetID)], model, who, draft)
            return json(clipsJSON(copies.map(\.id), now()))

        case "set_track":
            guard let tn = args["track"] as? String else { throw MCPToolError("track is needed (V1, A1…).") }
            let isVideo = tn.uppercased().hasPrefix("V")
            let kind: TrackKind = isVideo ? .video : .audio
            let n = tn.uppercased().trimmingCharacters(in: .whitespaces)
            guard let i = Int(n.dropFirst()), i >= 1, i <= p.tracks(kind).count else { throw MCPToolError("There's no \(tn).") }
            let id = p.tracks(kind)[i - 1].id
            let hidden = args["hidden"] as? Bool, muted = args["muted"] as? Bool, solo = args["solo"] as? Bool, locked = args["locked"] as? Bool
            let gain = double(args["gain_db"]).map { $0.clamped(to: -60...12) }
            let label = args["label"] as? String
            guard label != nil || hidden != nil || muted != nil || solo != nil || locked != nil || gain != nil else {
                throw MCPToolError("Give label, hidden, muted, solo, locked or gain_db.")
            }
            try await perform([.change(nil, "Track") { q in
                func edit(_ t: inout Track) {
                    if let label { t.rename(label) }
                    if let hidden { t.hidden = hidden }
                    if let muted { t.muted = muted }
                    if let solo { t.solo = solo }
                    if let locked { t.locked = locked }
                    if let gain { t.gainDB = gain }
                }
                if let j = q.videoTracks.firstIndex(where: { $0.id == id }) { edit(&q.videoTracks[j]) }
                if let j = q.audioTracks.firstIndex(where: { $0.id == id }) { edit(&q.audioTracks[j]) }
            }], model, who, draft)
            let t = now().tracks(kind)[i - 1]
            return json(["track": n, "label": t.name ?? "", "hidden": t.hidden, "muted": t.muted, "solo": t.solo, "locked": t.locked, "gain_db": round3(t.gainDB)])

        case "add_solid":
            let color = try colorArg(args["color"]) ?? .black
            let start = p.snapFrame(max(0, double(args["start"]) ?? 0))
            let length = p.snapFrame(max(1 / p.fps, double(args["duration"]) ?? 3))
            var edits: [MagicEdit] = []
            let track: UUID
            if let tn = args["track"] as? String {
                track = try trackArg(tn, p, kind: .video)
            } else if let free = p.videoTracks.first(where: { t in !t.locked && !p.clips.contains { $0.trackID == t.id && $0.start < start + length && $0.end > start } }) {
                track = free.id
            } else {
                track = UUID()
                edits.append(addTrackEdit(.video, id: track))
            }
            var solid = Clip(trackID: track, kind: .solid, start: start, duration: length)
            solid.color = color
            edits.append(.place([solid], asset: nil))
            try await perform(edits, model, who, draft)
            return json(clipsJSON([solid.id], now()))

        case "set_solid_color":
            let c = try clipArg(args, p)
            guard c.kind == .solid else { throw MCPToolError("That clip isn't a solid.") }
            guard let color = try colorArg(args["color"]) else { throw MCPToolError("color is needed, like #000000.") }
            try await perform([.change(c.id, "Color") { q in if let i = q.index(of: c.id) { q.clips[i].color = color } }], model, who, draft)
            return json(clipsJSON([c.id], now()))

        default:
            return nil
        }
    }
}
