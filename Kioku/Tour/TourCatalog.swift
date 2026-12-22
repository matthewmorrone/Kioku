import Foundation

// The steps of each first-visit tour, in the order they're shown, and the per-tour "seen"
// flags. Steps run from what everyone uses on day one to the rarer, more advanced controls, not
// in screen order.
enum TourCatalog {
    // The steps of a tour.
    static func steps(for tour: TourID) -> [TourStep] {
        switch tour {
        case .read:
            return [
                TourStep(target: .readText, title: "Tap a Word",
                         message: "Tap any word to look it up. The alternating colors show where Kioku split the text into words."),
                TourStep(target: .readEdit, title: "Edit",
                         message: "Tap to edit the text. Long-press for display options like furigana, line wrapping and colors."),
                TourStep(target: .readExtractWords, title: "Word List",
                         message: "Every word in the note, ready to save for study."),
                TourStep(target: .readLearn, title: "Learn",
                         message: "Sort the note's words into ones you know and ones you don't, then study the ones you don't."),
                TourStep(target: .readLyrics, title: "Audio & Lyrics",
                         message: "Attach a song or recording. Kioku lines the lyrics up with the audio so you can follow along."),
                TourStep(target: .readBreakdown, title: "Breakdown",
                         message: "Generate a line-by-line explanation of the note's vocabulary and grammar."),
                TourStep(target: .readReset, title: "Your Changes",
                         message: "See how you've changed the note's word splits and readings, and reset them to Kioku's own."),
            ]
        case .notes:
            return [
                TourStep(target: .notesNew, title: "New Note",
                         message: "Start a blank note and type or paste Japanese into it."),
                TourStep(target: .notesList, title: "Your Notes",
                         message: "Tap a note to read it. Long-press for rename, share, export and more."),
                TourStep(target: .notesImport, title: "Import",
                         message: "Bring in text from files, audio, the camera, a photo or a web page."),
                TourStep(target: .notesSort, title: "Sort",
                         message: "Order notes by date, length, difficulty, or how many of their words you still have to learn."),
            ]
        case .words:
            return [
                TourStep(target: .wordsSearch, title: "Search",
                         message: "Look up Japanese or English. Above the keyboard you can switch to radical lookup or handwriting."),
                TourStep(target: .wordsFilter, title: "Saved & History",
                         message: "Switch between your saved words and your lookup history, and filter by note or list."),
                TourStep(target: .wordsMore, title: "More",
                         message: "Edit, import word lists or subtitles, and browse words by frequency or JLPT level."),
            ]
        case .learn:
            return [
                TourStep(target: .learnPages, title: "Study Modes",
                         message: "Swipe left or right to switch between flashcards, multiple choice, matching, fill in the blank, cloze and the kana chart."),
            ]
        case .noteLearn:
            return [
                TourStep(target: .noteLearnProgress, title: "Your Progress",
                         message: "How many of this note's words you know, still have to learn, and haven't sorted yet."),
                TourStep(target: .noteLearnNextStep, title: "Next Step",
                         message: "Start here. First you sort the words, marking each Know or Don't Know. Then this button quizzes you on the ones you don't know, up to \(NoteLearnProgress.batchSize) at a time."),
                TourStep(target: .noteLearnLevels, title: "JLPT Levels",
                         message: "The same words by level. Tap a count to study just those, or the level to see its words."),
            ]
        }
    }

    // UserDefaults key recording that a tour has been shown.
    static func seenKey(for tour: TourID) -> String {
        "kioku.tour.seen.\(tour)"
    }
}
