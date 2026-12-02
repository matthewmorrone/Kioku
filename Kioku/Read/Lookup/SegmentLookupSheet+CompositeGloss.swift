import UIKit

extension SegmentLookupSheet {
    // Adds the whole-form meaning of an inflected form (言いたくない → "don't want to say") above the
    // lemma's senses, worked out from the deinflection chain (InflectionFormNames.applying) so it is
    // there on the first render: nothing is fetched, so the sheet never changes height afterwards.
    // Nothing for a word in its dictionary form, one the dictionary defines as a whole (思い出す), or a
    // form whose chain adds nothing to the gloss (te-form, polite, helper-word lines).
    func addCompositeGloss(
        for surface: String,
        primarySense: DictionaryEntrySense,
        to middleContentStack: UIStackView
    ) {
        guard let info = currentSheetLemmaInfo, info.lemma != surface,
              currentSheetDictionaryEntryDefines(surface) == false,
              let baseGloss = primarySense.glosses.first else { return }
        let gloss = InflectionFormNames.applying(info.chain, to: baseGloss)
        guard gloss != baseGloss, gloss != baseGloss.replacingOccurrences(of: "to ", with: "", options: .anchored) else { return }
        let label = UILabel()
        label.text = gloss
        label.font = .systemFont(ofSize: 15)
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .natural
        middleContentStack.addArrangedSubview(label)
    }

    // True when the shown entry has `surface` among its own spellings, so its senses already define
    // the whole form rather than one of its parts.
    func currentSheetDictionaryEntryDefines(_ surface: String) -> Bool {
        guard let entry = currentSheetDictionaryEntry else { return false }
        return entry.kanjiForms.contains { $0.text == surface } || entry.kanaForms.contains { $0.text == surface }
    }

    // True when the shown form is a word with a dictionary entry to save and open: the entry spells it,
    // or it is one word's plain inflection. A form built from several words that no entry spells
    // (歌い続けてゆく) is only its parts; those are saved and opened from their own rows.
    func shownFormHasOwnEntry(surface: String) -> Bool {
        guard currentSheetDictionaryEntry != nil else { return false }
        if currentSheetCompoundComponents.count <= 1 || currentSheetIsHeadWithHelpers { return true }
        return currentSheetDictionaryEntryDefines(surface)
    }

    // True when saving the shown form saves what it shows: one word's own spelling or plain inflection.
    // A head plus grammar (食べさせられた) opens as its head but has no star, since the save would
    // be the head alone while the page reads as the whole form.
    func shownFormIsSaveableWord(surface: String) -> Bool {
        guard currentSheetDictionaryEntry != nil else { return false }
        return currentSheetCompoundComponents.count <= 1 || currentSheetDictionaryEntryDefines(surface)
    }
}
