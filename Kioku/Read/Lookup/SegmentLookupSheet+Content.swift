import UIKit

// Caps for the compact meanings list in the lookup sheet. Three senses covers the dominant
// meanings of nearly all words without growing the sheet detent; highly polysemous entries
// collapse the tail into a "+N more" hint and full detail stays in the word-detail screen.
private let maxVisibleSheetSenses = 3
// Glosses within one sense are near-synonyms, so the first few carry the meaning.
private let maxGlossesPerSheetSense = 3
// "uk" (usually written in kana) is a note about spelling, not usage, and the sheet already shows
// the form the reader is looking at; every other misc tag is a usage label and is shown.
private let spellingOnlyMiscTags: Set<String> = ["uk"]

extension SegmentLookupSheet {
    // Padding between the definitions box's edge and its content (horizontal, vertical).
    static let middleContentInset = CGSize(width: 6, height: 6)

    // Builds one compact sense line: optional number, glosses (capped), and a dim part-of-speech
    // suffix. The primary sense renders at full size/color; later senses are smaller and dimmer
    // so the most common meaning stays visually dominant.
    func makeSheetSenseLabel(
        _ sense: DictionaryEntrySense,
        number: Int?,
        isPrimary: Bool,
        showsPos: Bool,
        maxLayoutWidth: CGFloat
    ) -> UILabel {
        let glossFont = UIFont.systemFont(ofSize: isPrimary ? 15 : 13)
        // Every meaning in full-strength text: the lighter size alone ranks the later senses.
        let glossColor: UIColor = .label
        let detailFont = UIFont.systemFont(ofSize: 12)

        let line = NSMutableAttributedString()
        if let number {
            line.append(NSAttributedString(
                string: "\(number). ",
                attributes: [.font: glossFont, .foregroundColor: UIColor.label]
            ))
        }

        var glossText = sense.glosses.prefix(maxGlossesPerSheetSense).joined(separator: "; ")
        if sense.glosses.count > maxGlossesPerSheetSense {
            glossText += "; …"
        }
        line.append(NSAttributedString(
            string: glossText,
            attributes: [.font: glossFont, .foregroundColor: glossColor]
        ))

        // Part of speech and this sense's own register / domain / dialect labels (as JMdict tags
        // them, so a derogatory or archaic sense says so on its own line) go on a line under the
        // glosses, in a readable grey, rather than trailing the meaning.
        var tagParts: [String] = []
        if showsPos, let pos = sense.pos, pos.isEmpty == false {
            tagParts.append(JMdictTagExpander.expandAll(pos))
        }
        let usageTags = sheetUsageTags(for: sense)
        if usageTags.isEmpty == false {
            tagParts.append(usageTags.joined(separator: ", "))
        }
        if tagParts.isEmpty == false {
            line.append(NSAttributedString(
                string: "\n" + tagParts.joined(separator: "  ·  "),
                attributes: [.font: detailFont, .foregroundColor: UIColor.label]
            ))
        }
        // s_inf usage notes ("esp. as 持ってる"), one per line under the glosses.
        for note in (sense.info ?? "").components(separatedBy: "\n") where note.isEmpty == false {
            line.append(NSAttributedString(
                string: "\n\(note)",
                attributes: [.font: detailFont, .foregroundColor: UIColor.label]
            ))
        }

        let label = UILabel()
        label.attributedText = line
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.preferredMaxLayoutWidth = maxLayoutWidth
        return label
    }

    // A sense's misc, field and dialect tags expanded to English, in that order, minus the
    // spelling-only flags. Source tags only: nothing is inferred from the glosses.
    private func sheetUsageTags(for sense: DictionaryEntrySense) -> [String] {
        [sense.misc, sense.field, sense.dialect]
            .compactMap { $0 }
            .flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
            .filter { $0.isEmpty == false && spellingOnlyMiscTags.contains($0) == false }
            .map(JMdictTagExpander.expand)
    }

    // Multi-line UILabels need preferredMaxLayoutWidth set before the first systemLayoutSizeFitting
    // pass so the detent resolver gets the wrapped height instead of single-line height. Without it,
    // the sheet detent renders at single-line height and the wrapped definition is clipped. The
    // lookup sheet is full-width; subtract container/stack padding to land on the label's actual
    // rendered width.
    func sheetContentWidth() -> CGFloat {
        max(200, activeScreenBounds().width) - (16 * 2) - (Self.middleContentInset.width * 2)
    }

    // Fills the empty middle for a surface with no dictionary entry: the guessed gloss once known,
    // a spinner while it's being fetched, and a Learn Spelling button. Starts the fetch the first
    // time a surface shows up here and re-renders the sheet when it lands.
    private func showGuessedGloss(
        for surface: String,
        in middleContentStack: UIStackView,
        parent: UIViewController?,
        provider: (@MainActor (String) async -> String?)?
    ) {
        if provider != nil || spellingGuessProvider != nil, guessedGlossSurface != surface {
            guessedGlossSurface = surface
            guessedGloss = nil
            guessedGlossIsSpelling = false
            glossGuessTask?.cancel()
            let spellingProvider = spellingGuessProvider
            glossGuessTask = Task { @MainActor [weak self, weak parent] in
                // A near dictionary spelling first (free, and a real entry); the AI only without one.
                var gloss: String?
                var isSpelling = false
                if let suggestion = await spellingProvider?(surface),
                   let meaning = suggestion.entry.senses.first?.glosses.prefix(3).joined(separator: "; ") {
                    gloss = "\(suggestion.spelling) · guess — \(meaning)"
                    isSpelling = true
                } else if let provider {
                    gloss = await provider(surface)
                }
                guard let self, Task.isCancelled == false, self.guessedGlossSurface == surface else { return }
                self.guessedGloss = gloss
                self.guessedGlossIsSpelling = isSpelling
                self.glossGuessTask = nil
                (parent as? SurfaceSheetViewController)?.updateMiddleContent()
            }
        }
        var hasContent = false
        if let guessedGloss, guessedGlossSurface == surface {
            middleContentStack.addArrangedSubview(makeGuessedGlossRow(
                guessedGloss,
                explanation: guessedGlossIsSpelling
                    ? "「\(surface)」 isn't in Kioku's dictionary. This is a word it has that the spelling may be an older or looser form of (ファ for ハ, イ for ー, and so on). It can be wrong."
                    : "「\(surface)」 isn't in Kioku's dictionary, so AI guessed this meaning from the line it appears in, and from the song breakdown when there is one. It can be wrong.",
                parent: parent
            ))
            hasContent = true
        } else if glossGuessTask != nil {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            middleContentStack.addArrangedSubview(spinner)
            hasContent = true
        }
        if let learnSpellingHandler {
            middleContentStack.addArrangedSubview(makeLearnSpellingButton(for: surface, handler: learnSpellingHandler))
            hasContent = true
        }
        middleContentStack.superview?.isHidden = hasContent == false
    }

    // The Learn Spelling button under an unknown word's guess.
    private func makeLearnSpellingButton(for surface: String, handler: @escaping @MainActor (String) -> Void) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = "Learn Spelling"
        configuration.image = UIImage(systemName: "character.book.closed")
        configuration.imagePadding = 6
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        let button = UIButton(configuration: configuration)
        button.contentHorizontalAlignment = .leading
        button.addAction(UIAction { _ in handler(surface) }, for: .touchUpInside)
        return button
    }

    // A guessed gloss, styled like a primary sense, with an ⓘ button beside it that explains where
    // the guess came from (`explanation`) in an alert over `parent`. Also the whole-form meaning
    // above an inflected word's senses.
    func makeGuessedGlossRow(_ gloss: String, explanation: String, parent: UIViewController?) -> UIView {
        let label = UILabel()
        label.text = gloss
        label.font = .systemFont(ofSize: 15)
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .natural
        label.preferredMaxLayoutWidth = sheetContentWidth() - 28

        let infoButton = UIButton(type: .system)
        infoButton.setImage(
            UIImage(systemName: "info.circle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13)),
            for: .normal
        )
        infoButton.tintColor = .label
        infoButton.accessibilityLabel = "Where this meaning comes from"
        infoButton.setContentHuggingPriority(.required, for: .horizontal)
        infoButton.addAction(UIAction { [weak parent] _ in
            let alert = UIAlertController(title: "AI Guess", message: explanation, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            parent?.present(alert, animated: true)
        }, for: .touchUpInside)

        let row = UIStackView(arrangedSubviews: [label, infoButton, UIView()])
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        return row
    }

    // The name readings of a surface JMdict doesn't have, one line each: the reading, the kind of
    // name, and its English rendering dimmed ("たなか  surname · Tanaka"). Styled like the sense
    // list, the first line primary.
    func makeNameList(_ names: [DictionaryName]) -> UIStackView {
        let list = UIStackView()
        list.axis = .vertical
        list.spacing = 4
        list.alignment = .fill
        for (index, name) in names.enumerated() {
            let isPrimary = index == 0
            let line = NSMutableAttributedString(
                string: name.reading,
                attributes: [.font: UIFont.systemFont(ofSize: isPrimary ? 15 : 13), .foregroundColor: isPrimary ? UIColor.label : UIColor.label]
            )
            let kinds = name.types.map(DictionaryStore.nameTypeLabel).joined(separator: ", ")
            let detail = [kinds, name.gloss].filter { $0.isEmpty == false }.joined(separator: " · ")
            line.append(NSAttributedString(
                string: "  \(detail)",
                attributes: [.font: UIFont.systemFont(ofSize: isPrimary ? 12 : 11), .foregroundColor: UIColor.label]
            ))
            let label = UILabel()
            label.attributedText = line
            label.numberOfLines = 0
            label.preferredMaxLayoutWidth = sheetContentWidth()
            list.addArrangedSubview(label)
        }
        return list
    }

    // "Also a name: もり · place, surname, female given name" — the one dim line under a word's
    // senses when the word is also a common name.
    func makeAlsoANameLabel(_ names: [DictionaryName]) -> UILabel {
        let text = names.map { name in
            ([name.reading] + [name.types.map(DictionaryStore.nameTypeLabel).joined(separator: ", ")])
                .filter { $0.isEmpty == false }
                .joined(separator: " · ")
        }.joined(separator: "; ")
        let label = UILabel()
        label.text = "Also a name: \(text)"
        label.font = .systemFont(ofSize: 12)
        label.textColor = .label
        label.numberOfLines = 0
        label.preferredMaxLayoutWidth = sheetContentWidth()
        return label
    }

    // Builds a body label for multi-line debug content.
    func makeSheetBodyLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        label.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        label.textColor = .label
        return label
    }

    // Rebuilds the middle content section with the most common definition gloss.
    // Hides the container when there is no content to display.
    // The parent view controller is used to present nested component lookup sheets.
    // selectedReading and selectedKanji filter senses via JMdict stagk/stagr restrictions so the
    // gloss matches the form the user is actually looking at — e.g. 様 read as よう shows
    // "appearance, manner" rather than 様's primary sense ("Mr/Mrs/Miss/Ms", which is stagr=さま).
    func updateMiddleContent(
        in middleContentStack: UIStackView,
        parent: UIViewController? = nil,
        selectedReading: String? = nil,
        selectedKanji: String? = nil,
        surface: String? = nil
    ) {
        for subview in middleContentStack.arrangedSubviews {
            middleContentStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        // An ambiguous form nobody has picked a word for yet: the possibilities alone, no meaning.
        if isAwaitingLookupCandidatePick {
            addLookupCandidateRows(to: middleContentStack, parent: parent)
            middleContentStack.superview?.isHidden = false
            return
        }

        var visibleSenses = DictionaryEntry.sensesLeadingWithKanaUsage(
            currentSheetDictionaryEntry?.senses(forReading: selectedReading, kanji: selectedKanji) ?? [],
            surface: surface
        ).filter { $0.glosses.isEmpty == false }
        guard visibleSenses.isEmpty == false else {
            // No dictionary on disk yet (first launch, or a new release still downloading): a
            // spinner instead of an empty sheet. The sheet is refreshed once the store is rebuilt.
            if DictionaryDownloadManager.isInstalled == false {
                let spinner = UIActivityIndicatorView(style: .medium)
                spinner.startAnimating()
                middleContentStack.addArrangedSubview(spinner)
                middleContentStack.superview?.isHidden = false
                return
            }
            // No entry but a known name (田中, 富良野): its name readings, no AI guess.
            if let surface, let names = nameLookupProvider?(surface), names.isEmpty == false {
                middleContentStack.addArrangedSubview(makeNameList(names))
                if let learnSpellingHandler {
                    middleContentStack.addArrangedSubview(makeLearnSpellingButton(for: surface, handler: learnSpellingHandler))
                }
                middleContentStack.superview?.isHidden = false
                return
            }
            // No entry: show a guessed gloss instead, with a spinner while it's fetched.
            if let surface, glossGuessProvider != nil || spellingGuessProvider != nil || learnSpellingHandler != nil {
                showGuessedGloss(for: surface, in: middleContentStack, parent: parent, provider: glossGuessProvider)
                return
            }
            middleContentStack.superview?.isHidden = true
            return
        }

        // The sense this sentence uses, when the words around it say so, moves to the top.
        if let entryID = currentSheetDictionaryEntry?.entryId, let senseID = preferredSenseProvider?(entryID),
           let index = visibleSenses.firstIndex(where: { $0.senseID == senseID }), index > 0 {
            visibleSenses.insert(visibleSenses.remove(at: index), at: 0)
        }

        let measuredContentWidth = sheetContentWidth()

        // Every word an ambiguous form can be (いった → 言う / 行く / 要る), above the shown word's senses.
        addLookupCandidateRows(to: middleContentStack, parent: parent)

        // What the whole form means (言いたくない → to not want to say), above the lemma's senses.
        if let surface {
            addCompositeGloss(for: surface, primarySense: visibleSenses[0], to: middleContentStack)
        }

        // A form built from several words (起こる + そう, 消える + ゆく) shows each word with its
        // meaning on one line instead of the first word's senses, which that line already gives.
        // A word with its own entry (思い出す) keeps its senses and gets the line underneath.
        let showsComponents = currentSheetCompoundComponents.count > 1
        let surfaceHasOwnEntry = surface.map { currentSheetDictionaryEntryDefines($0) } ?? false
        if showsComponents, surfaceHasOwnEntry == false {
            middleContentStack.addArrangedSubview(makeComponentSection(currentSheetCompoundComponents, parent: parent))
            middleContentStack.superview?.isHidden = false
            return
        }

        // Compact most-common-meanings list: JMdict orders senses by commonness, so the top
        // senses in array order are the word's dominant meanings. The primary sense renders
        // full-size; later senses render smaller and dimmer so the dominant meaning stays
        // scannable at a glance. Caps keep the sheet detent short for polysemous words
        // (する has 10+ senses); full sense detail lives in the word-detail screen.
        let senseList = UIStackView()
        senseList.axis = .vertical
        senseList.spacing = 4
        senseList.alignment = .fill
        var previousPos: String? = nil
        for (index, sense) in visibleSenses.prefix(maxVisibleSheetSenses).enumerated() {
            let senseLabel = makeSheetSenseLabel(
                sense,
                number: visibleSenses.count > 1 ? index + 1 : nil,
                isPrimary: index == 0,
                // JMdict pos carries forward across senses, so only tag a line when its pos
                // differs from the line above — repeating "noun" per line is noise.
                showsPos: sense.pos != previousPos,
                maxLayoutWidth: measuredContentWidth
            )
            senseList.addArrangedSubview(senseLabel)
            previousPos = sense.pos
        }
        if visibleSenses.count > maxVisibleSheetSenses {
            let moreLabel = UILabel()
            moreLabel.text = "+\(visibleSenses.count - maxVisibleSheetSenses) more"
            moreLabel.font = .systemFont(ofSize: 11, weight: .medium)
            moreLabel.textColor = .label
            senseList.addArrangedSubview(moreLabel)
        }
        middleContentStack.addArrangedSubview(senseList)
        // A word that is also a common name (森 もり, 光 ひかり): its usual name reading underneath.
        if let surface, let usualNames = nameLookupProvider?(surface).filter(\.isUsualReading), usualNames.isEmpty == false {
            middleContentStack.addArrangedSubview(makeAlsoANameLabel(usualNames))
        }
        if showsComponents {
            middleContentStack.addArrangedSubview(makeComponentSection(currentSheetCompoundComponents, parent: parent))
        }

        middleContentStack.superview?.isHidden = false
    }
}
