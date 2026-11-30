import UIKit

// View construction and action wiring for SurfaceSheetViewController.
// Split from the main file to keep each file under the 800-line preferred limit.
extension SurfaceSheetViewController {

    // Constructs the furigana header row, reading navigation arrows, and lemma label.
    func buildHeader() {
        guard let sheet else { return }
        let components = sheet.makeSheetHeaderView(surface: currentSurface, initialReading: sheet.currentSheetUniqueReadings.first)
        headerStack = components.stack
        headerRow = components.row
        lemmaLabel = components.lemmaLabel

        headerContainer = UIView()
        headerContainer.translatesAutoresizingMaskIntoConstraints = false

        prevReadingButton = UIButton(type: .system)
        prevReadingButton.translatesAutoresizingMaskIntoConstraints = false
        prevReadingButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        prevReadingButton.tintColor = .tertiaryLabel
        prevReadingButton.accessibilityLabel = "Previous Reading"

        nextReadingButton = UIButton(type: .system)
        nextReadingButton.translatesAutoresizingMaskIntoConstraints = false
        nextReadingButton.setImage(UIImage(systemName: "chevron.right"), for: .normal)
        nextReadingButton.tintColor = .tertiaryLabel
        nextReadingButton.accessibilityLabel = "Next Reading"

        speakButton = UIButton(type: .system)
        speakButton.translatesAutoresizingMaskIntoConstraints = false
        speakButton.setImage(UIImage(systemName: "speaker.wave.2"), for: .normal)
        speakButton.tintColor = .secondaryLabel
        speakButton.accessibilityLabel = "Speak"

        saveButton = UIButton(type: .system)
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        // Icon/tint/accessibility come from the shared three-state refresh so initial render
        // and post-toggle refreshes can't drift apart.
        updateSaveButtonAppearance()

        headerContainer.addSubview(headerStack)
        headerContainer.addSubview(prevReadingButton)
        headerContainer.addSubview(nextReadingButton)
        headerContainer.addSubview(speakButton)
        headerContainer.addSubview(saveButton)

        let readingButtonSize: CGFloat = 36
        NSLayoutConstraint.activate([
            headerStack.topAnchor.constraint(equalTo: headerContainer.topAnchor),
            headerStack.centerXAnchor.constraint(equalTo: headerContainer.centerXAnchor),
            headerStack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
            headerStack.leadingAnchor.constraint(greaterThanOrEqualTo: prevReadingButton.trailingAnchor, constant: 8),
            headerStack.trailingAnchor.constraint(lessThanOrEqualTo: nextReadingButton.leadingAnchor, constant: -8),

            prevReadingButton.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor),
            prevReadingButton.widthAnchor.constraint(equalToConstant: readingButtonSize),
            prevReadingButton.heightAnchor.constraint(equalToConstant: readingButtonSize),
            prevReadingButton.centerYAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: -18),

            nextReadingButton.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor),
            nextReadingButton.widthAnchor.constraint(equalToConstant: readingButtonSize),
            nextReadingButton.heightAnchor.constraint(equalToConstant: readingButtonSize),
            nextReadingButton.centerYAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: -18),

            // Speaker left of the headword, star right of it, on the headword's line; the sheet's
            // header width budget (sheetHeaderAvailableWidth) reserves their room.
            speakButton.trailingAnchor.constraint(equalTo: headerRow.leadingAnchor, constant: -SegmentLookupSheet.headerSideButtonGap),
            speakButton.leadingAnchor.constraint(greaterThanOrEqualTo: prevReadingButton.trailingAnchor, constant: 4),
            speakButton.widthAnchor.constraint(equalToConstant: SegmentLookupSheet.headerSideButtonSize),
            speakButton.heightAnchor.constraint(equalToConstant: SegmentLookupSheet.headerSideButtonSize),
            speakButton.centerYAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: -SegmentLookupSheet.headerSideButtonCenterInset),

            saveButton.leadingAnchor.constraint(equalTo: headerRow.trailingAnchor, constant: SegmentLookupSheet.headerSideButtonGap),
            saveButton.trailingAnchor.constraint(lessThanOrEqualTo: nextReadingButton.leadingAnchor, constant: -4),
            saveButton.widthAnchor.constraint(equalToConstant: SegmentLookupSheet.headerSideButtonSize),
            saveButton.heightAnchor.constraint(equalToConstant: SegmentLookupSheet.headerSideButtonSize),
            saveButton.centerYAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: -SegmentLookupSheet.headerSideButtonCenterInset),
        ])
        speakButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            SpeechSynthesisHelper.shared.speakWord(self.currentSurface, reading: self.displayedReading(), languageCode: "ja-JP")
        }, for: .touchUpInside)

        // Tapping the header row opens a custom reading alert.
        let headerTapHandler = ClosureTarget { [weak self] in
            // A long press for Copy/Share is not a tap on the header.
            guard self?.headerMenuDelegate?.isTapSuppressed != true else { return }
            self?.presentCustomReadingAlert()
        }
        let headerTapRecognizer = UITapGestureRecognizer(target: headerTapHandler, action: #selector(ClosureTarget.invoke))
        headerTapRecognizer.cancelsTouchesInView = false
        headerStack.isUserInteractionEnabled = true
        headerStack.addGestureRecognizer(headerTapRecognizer)
        // Long-press copy/share rides alongside the tap; the controller keeps the delegate alive.
        let menuDelegate = LookupHeaderMenuDelegate(
            surface: { [weak self] in self?.currentSurface ?? "" },
            // Offered only for kanji words, as the header tap is (allowsCustomReading).
            canEditReading: { [weak self] in self?.allowsCustomReading == true },
            editReading: { [weak self] in self?.presentCustomReadingAlert() },
            presenter: self
        )
        headerMenuDelegate = menuDelegate
        headerStack.addInteraction(UIContextMenuInteraction(delegate: menuDelegate))
        objc_setAssociatedObject(
            headerStack as Any,
            &SegmentLookupSheet.tapHandlerKey,
            headerTapHandler,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    // Constructs the split boundary editor panel (hidden by default).
    func buildSplitPanel() {
        splitPanelContainer = UIStackView()
        splitPanelContainer.translatesAutoresizingMaskIntoConstraints = false
        splitPanelContainer.axis = .vertical
        splitPanelContainer.spacing = 8
        splitPanelContainer.isHidden = true
        // isHidden doesn't collapse Auto Layout frames — explicit zero height prevents the
        // hidden split panel from pushing content out of the sheet's visible bounds.
        splitPanelCollapsedConstraint = splitPanelContainer.heightAnchor.constraint(equalToConstant: 0)
        splitPanelCollapsedConstraint.isActive = true

        let splitInputsRow = UIStackView()
        splitInputsRow.axis = .horizontal
        splitInputsRow.spacing = 12
        splitInputsRow.alignment = .center
        splitInputsRow.distribution = .fill

        leftInput = UITextField()
        leftInput.translatesAutoresizingMaskIntoConstraints = false
        leftInput.borderStyle = .roundedRect
        leftInput.font = .systemFont(ofSize: 22, weight: .medium)
        leftInput.textColor = .label
        leftInput.placeholder = "Left"
        leftInput.isUserInteractionEnabled = false
        leftInput.textAlignment = .right

        rightInput = UITextField()
        rightInput.translatesAutoresizingMaskIntoConstraints = false
        rightInput.borderStyle = .roundedRect
        rightInput.font = .systemFont(ofSize: 22, weight: .medium)
        rightInput.textColor = .label
        rightInput.placeholder = "Right"
        rightInput.isUserInteractionEnabled = false
        rightInput.textAlignment = .left

        let leftInputContainer = UIView()
        leftInputContainer.translatesAutoresizingMaskIntoConstraints = false
        leftInputTapButton = UIButton(type: .custom)
        leftInputTapButton.translatesAutoresizingMaskIntoConstraints = false
        leftInputTapButton.backgroundColor = .clear
        leftInputContainer.addSubview(leftInput)
        leftInputContainer.addSubview(leftInputTapButton)
        NSLayoutConstraint.activate([
            leftInput.topAnchor.constraint(equalTo: leftInputContainer.topAnchor),
            leftInput.leadingAnchor.constraint(equalTo: leftInputContainer.leadingAnchor),
            leftInput.trailingAnchor.constraint(equalTo: leftInputContainer.trailingAnchor),
            leftInput.bottomAnchor.constraint(equalTo: leftInputContainer.bottomAnchor),
            leftInputTapButton.topAnchor.constraint(equalTo: leftInputContainer.topAnchor),
            leftInputTapButton.leadingAnchor.constraint(equalTo: leftInputContainer.leadingAnchor),
            leftInputTapButton.trailingAnchor.constraint(equalTo: leftInputContainer.trailingAnchor),
            leftInputTapButton.bottomAnchor.constraint(equalTo: leftInputContainer.bottomAnchor),
        ])

        let rightInputContainer = UIView()
        rightInputContainer.translatesAutoresizingMaskIntoConstraints = false
        rightInputTapButton = UIButton(type: .custom)
        rightInputTapButton.translatesAutoresizingMaskIntoConstraints = false
        rightInputTapButton.backgroundColor = .clear
        rightInputContainer.addSubview(rightInput)
        rightInputContainer.addSubview(rightInputTapButton)
        NSLayoutConstraint.activate([
            rightInput.topAnchor.constraint(equalTo: rightInputContainer.topAnchor),
            rightInput.leadingAnchor.constraint(equalTo: rightInputContainer.leadingAnchor),
            rightInput.trailingAnchor.constraint(equalTo: rightInputContainer.trailingAnchor),
            rightInput.bottomAnchor.constraint(equalTo: rightInputContainer.bottomAnchor),
            rightInputTapButton.topAnchor.constraint(equalTo: rightInputContainer.topAnchor),
            rightInputTapButton.leadingAnchor.constraint(equalTo: rightInputContainer.leadingAnchor),
            rightInputTapButton.trailingAnchor.constraint(equalTo: rightInputContainer.trailingAnchor),
            rightInputTapButton.bottomAnchor.constraint(equalTo: rightInputContainer.bottomAnchor),
        ])

        let splitMoveControls = UIStackView()
        splitMoveControls.axis = .vertical
        splitMoveControls.spacing = 8
        splitMoveControls.alignment = .center
        splitMoveControls.distribution = .fillEqually

        let moveLeftIcon = UIImageView(image: UIImage(systemName: "arrow.left"))
        moveLeftIcon.translatesAutoresizingMaskIntoConstraints = false
        moveLeftIcon.tintColor = .secondaryLabel

        let moveRightIcon = UIImageView(image: UIImage(systemName: "arrow.right"))
        moveRightIcon.translatesAutoresizingMaskIntoConstraints = false
        moveRightIcon.tintColor = .secondaryLabel

        splitMoveControls.addArrangedSubview(moveLeftIcon)
        splitMoveControls.addArrangedSubview(moveRightIcon)

        let splitActionsRow = UIStackView()
        splitActionsRow.axis = .horizontal
        splitActionsRow.spacing = 12
        splitActionsRow.alignment = .fill
        splitActionsRow.distribution = .fillEqually

        cancelSplitButton = UIButton(type: .system)
        cancelSplitButton.translatesAutoresizingMaskIntoConstraints = false
        cancelSplitButton.setTitle("Cancel", for: .normal)
        cancelSplitButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        cancelSplitButton.tintColor = .systemBlue
        cancelSplitButton.backgroundColor = .tertiarySystemFill
        cancelSplitButton.layer.cornerRadius = 22

        applySplitButton = UIButton(type: .system)
        applySplitButton.translatesAutoresizingMaskIntoConstraints = false
        applySplitButton.setTitle("Apply", for: .normal)
        applySplitButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .semibold)
        applySplitButton.tintColor = .systemBlue
        applySplitButton.backgroundColor = .tertiarySystemFill
        applySplitButton.layer.cornerRadius = 22

        splitActionsRow.addArrangedSubview(cancelSplitButton)
        splitActionsRow.addArrangedSubview(applySplitButton)

        splitInputsRow.addArrangedSubview(leftInputContainer)
        splitInputsRow.addArrangedSubview(splitMoveControls)
        splitInputsRow.addArrangedSubview(rightInputContainer)

        NSLayoutConstraint.activate([
            leftInputContainer.heightAnchor.constraint(equalToConstant: 58),
            rightInputContainer.heightAnchor.constraint(equalToConstant: 58),
            moveLeftIcon.widthAnchor.constraint(equalToConstant: 28),
            moveLeftIcon.heightAnchor.constraint(equalToConstant: 22),
            moveRightIcon.widthAnchor.constraint(equalToConstant: 28),
            moveRightIcon.heightAnchor.constraint(equalToConstant: 22),
            cancelSplitButton.heightAnchor.constraint(equalToConstant: 44),
            applySplitButton.heightAnchor.constraint(equalToConstant: 44),
        ])

        // One row per possible split, each with its full score breakdown (numberOfLines = 0,
        // left-aligned). Per-line font/weight is set via attributedText in updateSplitCostLabel.
        let frequencyLabel = UILabel()
        frequencyLabel.translatesAutoresizingMaskIntoConstraints = false
        frequencyLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        frequencyLabel.textColor = .secondaryLabel
        frequencyLabel.textAlignment = .left
        frequencyLabel.numberOfLines = 0
        frequencyLabel.lineBreakMode = .byClipping
        splitCostLabel = frequencyLabel

        // The fixed `.medium` detent can't always fit a row per cut (a long word has many), so the
        // readout lives in a scroll view: it hugs its content up to a cap, and scrolls beyond it,
        // instead of silently clipping the last rows or crowding the title/buttons.
        let frequencyScroll = UIScrollView()
        frequencyScroll.translatesAutoresizingMaskIntoConstraints = false
        frequencyScroll.showsVerticalScrollIndicator = true
        frequencyScroll.clipsToBounds = true
        frequencyScroll.addSubview(frequencyLabel)
        let frequencyHugsContent = frequencyScroll.heightAnchor.constraint(equalTo: frequencyScroll.contentLayoutGuide.heightAnchor)
        frequencyHugsContent.priority = .defaultHigh
        let frequencyHeightCap = frequencyScroll.heightAnchor.constraint(lessThanOrEqualToConstant: 96)
        NSLayoutConstraint.activate([
            frequencyLabel.topAnchor.constraint(equalTo: frequencyScroll.contentLayoutGuide.topAnchor),
            frequencyLabel.bottomAnchor.constraint(equalTo: frequencyScroll.contentLayoutGuide.bottomAnchor),
            frequencyLabel.leadingAnchor.constraint(equalTo: frequencyScroll.contentLayoutGuide.leadingAnchor),
            frequencyLabel.trailingAnchor.constraint(equalTo: frequencyScroll.contentLayoutGuide.trailingAnchor),
            frequencyLabel.widthAnchor.constraint(equalTo: frequencyScroll.frameLayoutGuide.widthAnchor),
            frequencyHugsContent,
            frequencyHeightCap,
        ])
        splitCostScroll = frequencyScroll

        splitPanelContainer.addArrangedSubview(splitInputsRow)
        splitPanelContainer.addArrangedSubview(frequencyScroll)
        splitPanelContainer.addArrangedSubview(splitActionsRow)
        updateSplitCostLabel()
    }

    // Constructs the segmentation-actions row (merge-left, split, merge-right).
    func buildActionMenu() {
        actionMenuContainer = UIView()
        actionMenuContainer.translatesAutoresizingMaskIntoConstraints = false
        actionMenuContainer.backgroundColor = .secondarySystemBackground
        actionMenuContainer.layer.cornerRadius = 10

        // Bottom row: merge-left, split, merge-right.
        let actionMenuStack = UIStackView()
        actionMenuStack.translatesAutoresizingMaskIntoConstraints = false
        actionMenuStack.axis = .horizontal
        actionMenuStack.spacing = 8
        actionMenuStack.alignment = .fill
        actionMenuStack.distribution = .fillEqually

        mergeLeftButton = UIButton(type: .system)
        mergeLeftButton.translatesAutoresizingMaskIntoConstraints = false
        mergeLeftButton.setImage(UIImage(systemName: "arrow.left.to.line.compact"), for: .normal)
        mergeLeftButton.tintColor = .secondaryLabel
        mergeLeftButton.backgroundColor = .tertiarySystemFill
        mergeLeftButton.layer.cornerRadius = 8

        splitButton = UIButton(type: .system)
        splitButton.translatesAutoresizingMaskIntoConstraints = false
        splitButton.setImage(UIImage(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right"), for: .normal)
        splitButton.tintColor = .secondaryLabel
        splitButton.backgroundColor = .tertiarySystemFill
        splitButton.layer.cornerRadius = 8

        mergeRightButton = UIButton(type: .system)
        mergeRightButton.translatesAutoresizingMaskIntoConstraints = false
        mergeRightButton.setImage(UIImage(systemName: "arrow.right.to.line.compact"), for: .normal)
        mergeRightButton.tintColor = .secondaryLabel
        mergeRightButton.backgroundColor = .tertiarySystemFill
        mergeRightButton.layer.cornerRadius = 8

        actionMenuStack.addArrangedSubview(mergeLeftButton)
        actionMenuStack.addArrangedSubview(splitButton)
        actionMenuStack.addArrangedSubview(mergeRightButton)

        let actionMenuOuterStack = UIStackView(arrangedSubviews: [actionMenuStack])
        actionMenuOuterStack.translatesAutoresizingMaskIntoConstraints = false
        actionMenuOuterStack.axis = .vertical
        actionMenuOuterStack.spacing = 8
        actionMenuOuterStack.alignment = .fill

        actionMenuContainer.addSubview(actionMenuOuterStack)
        NSLayoutConstraint.activate([
            actionMenuOuterStack.topAnchor.constraint(equalTo: actionMenuContainer.topAnchor, constant: 6),
            actionMenuOuterStack.leadingAnchor.constraint(equalTo: actionMenuContainer.leadingAnchor, constant: 6),
            actionMenuOuterStack.trailingAnchor.constraint(equalTo: actionMenuContainer.trailingAnchor, constant: -6),
            actionMenuOuterStack.bottomAnchor.constraint(equalTo: actionMenuContainer.bottomAnchor, constant: -6),
            actionMenuStack.heightAnchor.constraint(equalToConstant: 44),
        ])

    }

    // Builds the vertical content stack between the header and the action menu,
    // wrapped in a rounded container matching the action menu styling.
    func buildMiddleContent() {
        middleContentContainer = UIView()
        middleContentContainer.translatesAutoresizingMaskIntoConstraints = false
        middleContentContainer.backgroundColor = .secondarySystemBackground
        middleContentContainer.layer.cornerRadius = 10
        // The definitions are the link to the word's detail page; long-press offers the line's
        // Explain Line and lyrics/breakdown jumps. Buttons inside (chips, candidates) take their own taps first.
        middleContentTapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleMiddleContentTap))
        middleContentTapRecognizer.delegate = self
        middleContentContainer.addGestureRecognizer(middleContentTapRecognizer)
        middleContentContainer.addInteraction(UIContextMenuInteraction(delegate: self))

        middleContentStack = UIStackView()
        middleContentStack.translatesAutoresizingMaskIntoConstraints = false
        middleContentStack.axis = .vertical
        middleContentStack.spacing = 12
        middleContentStack.alignment = .fill

        middleContentContainer.addSubview(middleContentStack)
        NSLayoutConstraint.activate([
            middleContentStack.topAnchor.constraint(equalTo: middleContentContainer.topAnchor, constant: SegmentLookupSheet.middleContentInset.height),
            middleContentStack.leadingAnchor.constraint(equalTo: middleContentContainer.leadingAnchor, constant: SegmentLookupSheet.middleContentInset.width),
            middleContentStack.trailingAnchor.constraint(equalTo: middleContentContainer.trailingAnchor, constant: -SegmentLookupSheet.middleContentInset.width),
            middleContentStack.bottomAnchor.constraint(equalTo: middleContentContainer.bottomAnchor, constant: -SegmentLookupSheet.middleContentInset.height),
        ])
    }

    // Adds all major subviews to the controller's root view and activates layout constraints.
    func layoutRootSubviews() {
        view.addSubview(headerContainer)
        view.addSubview(splitPanelContainer)
        view.addSubview(middleContentContainer)
        view.addSubview(actionMenuContainer)

        NSLayoutConstraint.activate([
            headerContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            headerContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            headerContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            splitPanelContainer.topAnchor.constraint(equalTo: headerContainer.bottomAnchor, constant: 8),
            splitPanelContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            splitPanelContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            middleContentContainer.topAnchor.constraint(equalTo: splitPanelContainer.bottomAnchor, constant: 16),
            middleContentContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            middleContentContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            middleContentContainer.bottomAnchor.constraint(lessThanOrEqualTo: actionMenuContainer.topAnchor, constant: -12),
            actionMenuContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionMenuContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            actionMenuContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        ])

        // Inactive by default; setSplitEditorVisible(true) activates it to reclaim the definitions'
        // vertical space for the split panel so the header title isn't clipped in the medium detent.
        middleContentCollapsedConstraint = middleContentContainer.heightAnchor.constraint(equalToConstant: 0)
    }

    // Connects all button and gesture targets after the view hierarchy is established.
    func wireActions() {
        saveButton.addAction(UIAction { [weak self] _ in
            self?.sheet?.sheetSaveToggle?()
            self?.updateSaveButtonAppearance()
        }, for: .touchUpInside)

        prevReadingButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let total = currentReadings.count
            guard total > 1 else { return }
            customReading = nil
            currentReadingIndex = (currentReadingIndex - 1 + total) % total
            syncLemmaAndEntryToCurrentReading()
            syncFuriganaToCurrentIndex()
            applyCurrentReadingSelection()
            updateLemmaChain()
            updateMiddleContent()
        }, for: .touchUpInside)

        nextReadingButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let total = currentReadings.count
            guard total > 1 else { return }
            customReading = nil
            currentReadingIndex = (currentReadingIndex + 1) % total
            syncLemmaAndEntryToCurrentReading()
            syncFuriganaToCurrentIndex()
            applyCurrentReadingSelection()
            updateLemmaChain()
            updateMiddleContent()
        }, for: .touchUpInside)

        mergeLeftButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let callback = currentOnMergeLeft {
                // Callback provided — a nil return means the model rejected the merge (e.g. illegal boundary).
                // Do not fall back to string concatenation; the model's rejection stands.
                guard let mergeResult = callback() else { return }
                updateCurrentSurface(mergeResult)
            } else if let leftNeighbor = currentLeftNeighborSurface {
                // No callback — display-only context where merge is not backed by the model.
                currentSurface = leftNeighbor + currentSurface
                currentLeftNeighborSurface = nil
                syncFuriganaToCurrentIndex()
            } else {
                return
            }
            refreshSplitButtonAvailability()
            if isSplitEditorVisible { resetSplitInputs(using: currentSurface) }
            refreshSegmentDependentPanels()
        }, for: .touchUpInside)

        mergeRightButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let callback = currentOnMergeRight {
                // Callback provided — a nil return means the model rejected the merge (e.g. illegal boundary).
                // Do not fall back to string concatenation; the model's rejection stands.
                guard let mergeResult = callback() else { return }
                updateCurrentSurface(mergeResult)
            } else if let rightNeighbor = currentRightNeighborSurface {
                // No callback — display-only context where merge is not backed by the model.
                currentSurface = currentSurface + rightNeighbor
                currentRightNeighborSurface = nil
                syncFuriganaToCurrentIndex()
            } else {
                return
            }
            refreshSplitButtonAvailability()
            if isSplitEditorVisible { resetSplitInputs(using: currentSurface) }
            refreshSegmentDependentPanels()
        }, for: .touchUpInside)

        splitButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let characters = Array(currentSurface)
            guard characters.count > 1 else { return }
            if characters.count == 2 {
                let offset = String(characters[0]).utf16.count
                if let splitResult = currentOnSplitApply?(offset) {
                    updateCurrentSurface(splitResult)
                    refreshSegmentDependentPanels()
                }
                return
            }
            setSplitEditorVisible(true)
            resetSplitInputs(using: currentSurface)
            splitEntryLeftValue = leftSplitValue
            splitEntryRightValue = rightSplitValue
        }, for: .touchUpInside)

        leftInputTapButton.addAction(UIAction { [weak self] _ in
            guard let self, rightSplitValue.count > 1, let movedCharacter = rightSplitValue.first else { return }
            rightSplitValue.removeFirst()
            leftSplitValue.append(movedCharacter)
            leftInput.text = leftSplitValue
            rightInput.text = rightSplitValue
            let isSplitValid = leftSplitValue.isEmpty == false && rightSplitValue.isEmpty == false
            applySplitButton.isEnabled = isSplitValid
            applySplitButton.alpha = applySplitButton.isEnabled ? 1 : 0.5
            leftInputTapButton.isEnabled = rightSplitValue.count > 1
            leftInputTapButton.alpha = leftInputTapButton.isEnabled ? 1 : 0.45
            rightInputTapButton.isEnabled = leftSplitValue.isEmpty == false
            rightInputTapButton.alpha = rightInputTapButton.isEnabled ? 1 : 0.45
        }, for: .touchUpInside)

        rightInputTapButton.addAction(UIAction { [weak self] _ in
            guard let self, leftSplitValue.count > 1, let movedCharacter = leftSplitValue.last else { return }
            leftSplitValue.removeLast()
            rightSplitValue = String(movedCharacter) + rightSplitValue
            leftInput.text = leftSplitValue
            rightInput.text = rightSplitValue
            let isSplitValid = leftSplitValue.isEmpty == false && rightSplitValue.isEmpty == false
            applySplitButton.isEnabled = isSplitValid
            applySplitButton.alpha = applySplitButton.isEnabled ? 1 : 0.5
            leftInputTapButton.isEnabled = rightSplitValue.isEmpty == false
            leftInputTapButton.alpha = leftInputTapButton.isEnabled ? 1 : 0.45
            rightInputTapButton.isEnabled = leftSplitValue.count > 1
            rightInputTapButton.alpha = rightInputTapButton.isEnabled ? 1 : 0.45
        }, for: .touchUpInside)

        cancelSplitButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            leftSplitValue = splitEntryLeftValue
            rightSplitValue = splitEntryRightValue
            leftInput.text = leftSplitValue
            rightInput.text = rightSplitValue
            setSplitEditorVisible(false)
        }, for: .touchUpInside)

        applySplitButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            let splitOffset = leftSplitValue.utf16.count
            if let callback = currentOnSplitApply {
                // Callback provided — a nil return means the model rejected the split (e.g. invalid offset).
                // Do not fall back to string concatenation; the model's rejection stands.
                guard let splitResult = callback(splitOffset) else { return }
                updateCurrentSurface(splitResult)
            } else {
                // No callback — display-only context where split is not backed by the model.
                currentSurface = leftSplitValue + rightSplitValue
                syncFuriganaToCurrentIndex()
            }
            refreshSplitButtonAvailability()
            setSplitEditorVisible(false)
            refreshSegmentDependentPanels()
        }, for: .touchUpInside)

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(handleSheetSwipe(_:)))
        swipeLeft.direction = .left
        view.addGestureRecognizer(swipeLeft)

        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(handleSheetSwipe(_:)))
        swipeRight.direction = .right
        view.addGestureRecognizer(swipeRight)
    }
}

extension SurfaceSheetViewController: UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
    // Leaves taps on a word chip (which drills into that word) to the chip, so they don't also
    // open the detail page.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== middleContentContainer {
            if current.gestureRecognizers?.contains(where: { $0 is ClosureTapGesture }) == true { return false }
            view = current.superview
        }
        return true
    }

    // Opens the shown word's detail page when the definitions are tapped.
    @objc func handleMiddleContentTap() {
        openWordDetail()
    }

    // The definitions' long-press menu: explain this line, and jump to it in the note's lyrics view
    // or breakdown, whichever the note has. Built per press so the actions target the segment shown now.
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        var actions: [UIAction] = []
        if let explainLine = sheet?.explainLineHandler {
            actions.append(UIAction(title: "Explain Line", image: UIImage(systemName: "text.bubble")) { _ in
                DispatchQueue.main.async { explainLine() }
            })
        }
        let destinations = sheet?.sheetLineDestinationsProvider?() ?? []
        if let openLineIn = sheet?.sheetOpenLineIn {
            actions += lineDestinationActions(destinations, openLineIn: openLineIn)
        }
        guard actions.isEmpty == false else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in UIMenu(children: actions) }
    }

    // One menu action per place the line can be opened in.
    private func lineDestinationActions(
        _ destinations: [ReadNoteDestination],
        openLineIn: @escaping (ReadNoteDestination) -> Void
    ) -> [UIAction] {
        destinations.compactMap { destination in
            switch destination {
            case .lyrics:
                return UIAction(title: "Open Line in Lyrics", image: UIImage(systemName: "music.mic")) { _ in
                    DispatchQueue.main.async { openLineIn(.lyrics) }
                }
            case .breakdown:
                return UIAction(title: "Open Line in Breakdown", image: UIImage(systemName: "sparkles.rectangle.stack")) { _ in
                    DispatchQueue.main.async { openLineIn(.breakdown) }
                }
            case .text:
                return nil
            }
        }
    }
}
