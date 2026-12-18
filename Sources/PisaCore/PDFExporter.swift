import CoreGraphics
import CoreText
import Foundation

public enum PDFExporter {
    public static let defaultBrandMarkBars: [[Double]] = [
        [222, 280, 92, 150],
        [344, 250, 92, 310],
        [466, 210, 92, 600],
        [588, 250, 92, 285],
        [710, 255, 92, 230],
    ]

    private enum Layout {
        static let pageWidth: CGFloat = 595.28
        static let pageHeight: CGFloat = 841.89
        static let horizontalMargin: CGFloat = 48
        static let topMargin: CGFloat = 34
        static let bottomMargin: CGFloat = 30
        static let contentWidth: CGFloat = pageWidth - horizontalMargin * 2

        static let brandMarkSize: CGFloat = 14
        static let brandGap: CGFloat = 6
        static let headerPaddingBelowBrand: CGFloat = 10
        static let headerGapToContent: CGFloat = 20
        static let headerHairlineYFromTop: CGFloat = topMargin + brandMarkSize + headerPaddingBelowBrand
        static let contentTopYFromTop: CGFloat = headerHairlineYFromTop + headerGapToContent
        static let headerTitleMaxWidth: CGFloat = 320

        static let footerTextHeight: CGFloat = 12
        static let footerHairlinePadding: CGFloat = 10
        static let footerGapToContent: CGFloat = 14
        static let footerHairlineYFromBottom: CGFloat = bottomMargin + footerTextHeight + footerHairlinePadding
        static let contentBottomYFromBottom: CGFloat = footerHairlineYFromBottom + footerGapToContent
        static let contentBottomYFromTop: CGFloat = pageHeight - contentBottomYFromBottom

        static let titleBottomGap: CGFloat = 6
        static let metadataBottomPadding: CGFloat = 15
        static let titleDividerGap: CGFloat = 18
        static let hairlineWidth: CGFloat = 0.75

        static let speakerColumnWidth: CGFloat = 116
        static let columnGap: CGFloat = 18
        static let speechColumnX: CGFloat = horizontalMargin + speakerColumnWidth + columnGap
        static let speechColumnWidth: CGFloat = contentWidth - speakerColumnWidth - columnGap

        static let speakerTimecodeGap: CGFloat = 2
        static let turnSpacing: CGFloat = 13
        static let minRemainingToKeepTurn: CGFloat = 38
        static let minRemainingToSplitWholeTurn: CGFloat = 48
    }

    private struct Palette {
        let ink = CGColor(srgbRed: 0.08727, green: 0.09624, blue: 0.10585, alpha: 1)
        let bodyInk = CGColor(srgbRed: 0.110, green: 0.125, blue: 0.141, alpha: 1)
        let brandMarkInk = CGColor(srgbRed: 0.192, green: 0.212, blue: 0.235, alpha: 1)
        let meSpeakerInk = CGColor(srgbRed: 0.13376, green: 0.45195, blue: 0.13214, alpha: 1)
        let metaInk = CGColor(srgbRed: 0.361, green: 0.392, blue: 0.431, alpha: 1)
        let mutedInk = CGColor(srgbRed: 0.494, green: 0.529, blue: 0.569, alpha: 1)
        let headerRightInk = CGColor(srgbRed: 0.533, green: 0.569, blue: 0.608, alpha: 1)
        let metaDotInk = CGColor(srgbRed: 0.714, green: 0.749, blue: 0.784, alpha: 1)
        let hairline = CGColor(srgbRed: 0.918, green: 0.929, blue: 0.941, alpha: 1)
        let titleDivider = CGColor(srgbRed: 0.867, green: 0.886, blue: 0.906, alpha: 1)
    }

    private struct FontSet {
        let brand: CTFont
        let headerRight: CTFont
        let title: CTFont
        let metadata: CTFont
        let speaker: CTFont
        let timecode: CTFont
        let speech: CTFont
        let footer: CTFont

        init() {
            brand = PDFExporter.semiboldSystemFont(size: 10.5)
            headerRight = PDFExporter.regularSystemFont(size: 9.5)
            title = PDFExporter.semiboldSystemFont(size: 20)
            metadata = PDFExporter.regularSystemFont(size: 10.5)
            speaker = PDFExporter.semiboldSystemFont(size: 10.5)
            timecode = PDFExporter.monoFont(size: 9.5)
            speech = PDFExporter.regularSystemFont(size: 10.5)
            footer = PDFExporter.monoFont(size: 9.5)
        }
    }

    private struct TurnSlice {
        let segmentIndex: Int
        let isContinuation: Bool
        let speakerAttr: NSAttributedString
        let speakerHeight: CGFloat
        let speakerYOffset: CGFloat
        let timecodeAttr: NSAttributedString?
        let timecodeHeight: CGFloat
        let speechFramesetter: CTFramesetter
        let speechRange: CFRange
        let speechHeight: CGFloat
        let yFromTop: CGFloat
        let height: CGFloat
    }

    private struct PageLayout {
        var slices: [TurnSlice] = []
    }

    public static func render(
        _ meeting: Meeting,
        brandMarkBars: [[Double]] = defaultBrandMarkBars,
        calendar: Calendar = .current,
        locale: Locale = PisaL10n.currentLocale
    ) -> Data {
        let palette = Palette()
        let fonts = FontSet()
        let language = ResolvedInterfaceLanguage(locale: locale)

        let trimmedTitle = singleLine(meeting.title)
        let metadataTitle = trimmedTitle.isEmpty ? PisaL10n.tr("Расшифровка встречи", language: language) : trimmedTitle
        let displayTitle = typographicText(trimmedTitle.isEmpty ? PisaL10n.tr("Без названия", language: language) : trimmedTitle)

        let titleAttr = makeTitleAttributedString(displayTitle, fonts: fonts, palette: palette)
        let titleFramesetter = CTFramesetterCreateWithAttributedString(titleAttr)
        let titleHeight = measureHeight(framesetter: titleFramesetter, width: Layout.contentWidth)

        let metadataAttr = makeMetadataAttributedString(
            meeting: meeting,
            calendar: calendar,
            locale: locale,
            fonts: fonts,
            palette: palette
        )
        let metadataFramesetter = CTFramesetterCreateWithAttributedString(metadataAttr)
        let metadataHeight = measureHeight(framesetter: metadataFramesetter, width: Layout.contentWidth)

        let titleBlockBottomY = Layout.contentTopYFromTop
            + titleHeight
            + Layout.titleBottomGap
            + metadataHeight
            + Layout.metadataBottomPadding
        let firstTurnY = titleBlockBottomY + Layout.titleDividerGap

        let pages = paginateSegments(
            meeting.segments,
            firstPageStartY: firstTurnY,
            language: language,
            fonts: fonts,
            palette: palette
        )

        let auxiliaryInfo: [CFString: Any] = [
            kCGPDFContextCreator: "Pisa",
            kCGPDFContextTitle: metadataTitle,
        ]

        var mediaBox = CGRect(x: 0, y: 0, width: Layout.pageWidth, height: Layout.pageHeight)
        guard let mutableData = CFDataCreateMutable(nil, 0),
              let consumer = CGDataConsumer(data: mutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, auxiliaryInfo as CFDictionary)
        else {
            return Data()
        }

        let totalPages = max(1, pages.count)

        for (pageIndex, page) in pages.enumerated() {
            context.beginPDFPage(nil)

            drawRunningHeader(
                in: context,
                pageIndex: pageIndex,
                displayTitle: displayTitle,
                language: language,
                brandMarkBars: brandMarkBars,
                fonts: fonts,
                palette: palette
            )

            if pageIndex == 0 {
                drawTitleBlock(
                    in: context,
                    titleFramesetter: titleFramesetter,
                    titleLength: titleAttr.length,
                    titleHeight: titleHeight,
                    metadataFramesetter: metadataFramesetter,
                    metadataLength: metadataAttr.length,
                    metadataHeight: metadataHeight,
                    dividerYFromTop: titleBlockBottomY,
                    palette: palette
                )
            }

            for slice in page.slices {
                drawTurnSlice(slice, in: context)
            }

            drawRunningFooter(
                in: context,
                pageIndex: pageIndex,
                totalPages: totalPages,
                fonts: fonts,
                palette: palette
            )

            context.endPDFPage()
        }

        context.closePDF()
        return mutableData as Data
    }

    // MARK: - Pagination

    private static func paginateSegments(
        _ segments: [TranscriptSegment],
        firstPageStartY: CGFloat,
        language: ResolvedInterfaceLanguage,
        fonts: FontSet,
        palette: Palette
    ) -> [PageLayout] {
        var pages: [PageLayout] = [PageLayout()]
        var currentY = firstPageStartY
        let pageTopY = Layout.contentTopYFromTop
        let pageBottomY = Layout.contentBottomYFromTop
        let fullPageHeight = pageBottomY - pageTopY

        let speakerParagraph = makeParagraphStyle(lineHeight: 14.2)
        let timecodeParagraph = makeParagraphStyle(lineHeight: 12.5)
        let speechParagraph = makeParagraphStyle(lineHeight: 15.8)

        let speakerAttrKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorAttrKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let paragraphAttrKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)

        for (segmentIndex, segment) in segments.enumerated() {
            guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }

            let speechText = typographicText(segment.displayText)
            let speechAttr = NSAttributedString(
                string: speechText,
                attributes: [
                    speakerAttrKey: fonts.speech,
                    colorAttrKey: palette.bodyInk,
                    paragraphAttrKey: speechParagraph,
                ]
            )
            let speechLength = speechAttr.length
            guard speechLength > 0 else { continue }

            let speechFramesetter = CTFramesetterCreateWithAttributedString(speechAttr)

            let primarySpeakerColor = segment.speaker == "Я" ? palette.meSpeakerInk : palette.ink
            let displaySpeaker = PisaL10n.displaySpeakerName(segment.speaker, language: language)
            let primarySpeakerAttr = NSAttributedString(
                string: displaySpeaker,
                attributes: [
                    speakerAttrKey: fonts.speaker,
                    colorAttrKey: primarySpeakerColor,
                    paragraphAttrKey: speakerParagraph,
                ]
            )
            let continuationSpeakerAttr = NSAttributedString(
                string: displaySpeaker,
                attributes: [
                    speakerAttrKey: fonts.speaker,
                    colorAttrKey: palette.headerRightInk,
                    paragraphAttrKey: speakerParagraph,
                ]
            )
            let timecodeAttr = NSAttributedString(
                string: timecode(segment.start),
                attributes: [
                    speakerAttrKey: fonts.timecode,
                    colorAttrKey: palette.mutedInk,
                    paragraphAttrKey: timecodeParagraph,
                ]
            )

            let primarySpeakerFramesetter = CTFramesetterCreateWithAttributedString(primarySpeakerAttr)
            let primarySpeakerHeight = measureHeight(
                framesetter: primarySpeakerFramesetter,
                width: Layout.speakerColumnWidth
            )
            let continuationSpeakerFramesetter = CTFramesetterCreateWithAttributedString(continuationSpeakerAttr)
            let continuationSpeakerHeight = measureHeight(
                framesetter: continuationSpeakerFramesetter,
                width: Layout.speakerColumnWidth
            )
            let timecodeFramesetter = CTFramesetterCreateWithAttributedString(timecodeAttr)
            let timecodeHeight = measureHeight(
                framesetter: timecodeFramesetter,
                width: Layout.speakerColumnWidth
            )

            let primarySpeakerBaseline = firstBaselineOffsetFromTop(
                framesetter: primarySpeakerFramesetter,
                range: CFRange(location: 0, length: primarySpeakerAttr.length),
                width: Layout.speakerColumnWidth,
                height: primarySpeakerHeight + 4
            )
            let continuationSpeakerBaseline = firstBaselineOffsetFromTop(
                framesetter: continuationSpeakerFramesetter,
                range: CFRange(location: 0, length: continuationSpeakerAttr.length),
                width: Layout.speakerColumnWidth,
                height: continuationSpeakerHeight + 4
            )

            var currentLocation = 0
            while currentLocation < speechLength {
                let isContinuation = currentLocation > 0
                let speakerAttr = isContinuation ? continuationSpeakerAttr : primarySpeakerAttr
                let speakerHeight = isContinuation ? continuationSpeakerHeight : primarySpeakerHeight
                let speakerBaseline = isContinuation ? continuationSpeakerBaseline : primarySpeakerBaseline
                let sliceTimecodeAttr: NSAttributedString? = isContinuation ? nil : timecodeAttr
                let sliceTimecodeHeight: CGFloat = isContinuation ? 0 : timecodeHeight

                let remainingRange = CFRange(location: currentLocation, length: speechLength - currentLocation)
                let fullRemainingSpeechHeight = measureHeight(
                    framesetter: speechFramesetter,
                    range: remainingRange,
                    width: Layout.speechColumnWidth
                )
                let speechBaseline = firstBaselineOffsetFromTop(
                    framesetter: speechFramesetter,
                    range: remainingRange,
                    width: Layout.speechColumnWidth,
                    height: fullRemainingSpeechHeight + 4
                )
                let speakerYOffset = max(0, speechBaseline - speakerBaseline)
                let leftColumnHeight = speakerYOffset + speakerHeight
                    + (isContinuation ? 0 : (Layout.speakerTimecodeGap + sliceTimecodeHeight))
                let fullRemainingTurnHeight = max(leftColumnHeight, fullRemainingSpeechHeight)

                let remainingPageHeight = pageBottomY - currentY
                let isAtPageTop = abs(currentY - pageTopY) < 0.5

                if fullRemainingTurnHeight <= remainingPageHeight {
                    let slice = TurnSlice(
                        segmentIndex: segmentIndex,
                        isContinuation: isContinuation,
                        speakerAttr: speakerAttr,
                        speakerHeight: speakerHeight,
                        speakerYOffset: speakerYOffset,
                        timecodeAttr: sliceTimecodeAttr,
                        timecodeHeight: sliceTimecodeHeight,
                        speechFramesetter: speechFramesetter,
                        speechRange: remainingRange,
                        speechHeight: fullRemainingSpeechHeight,
                        yFromTop: currentY,
                        height: fullRemainingTurnHeight
                    )
                    pages[pages.count - 1].slices.append(slice)
                    currentY += fullRemainingTurnHeight + Layout.turnSpacing
                    currentLocation = speechLength
                    continue
                }

                let wholeTurnFitsFreshPage = fullRemainingTurnHeight <= fullPageHeight
                let shouldBreakBeforePlacing = !isAtPageTop && (
                    remainingPageHeight < Layout.minRemainingToKeepTurn
                        || remainingPageHeight < leftColumnHeight
                        || (wholeTurnFitsFreshPage && remainingPageHeight < Layout.minRemainingToSplitWholeTurn)
                )

                if shouldBreakBeforePlacing {
                    pages.append(PageLayout())
                    currentY = pageTopY
                    continue
                }

                let testRect = CGRect(x: 0, y: 0, width: Layout.speechColumnWidth, height: max(1, remainingPageHeight))
                let testPath = CGPath(rect: testRect, transform: nil)
                let testFrame = CTFramesetterCreateFrame(speechFramesetter, remainingRange, testPath, nil)
                let visibleRange = CTFrameGetVisibleStringRange(testFrame)

                if visibleRange.length <= 0 {
                    if !isAtPageTop {
                        pages.append(PageLayout())
                        currentY = pageTopY
                        continue
                    } else {
                        // Guard against zero-progress infinite loop on a fresh page.
                        let forcedLength = min(speechLength - currentLocation, 1)
                        let forcedRange = CFRange(location: currentLocation, length: forcedLength)
                        let forcedSpeechHeight = measureHeight(
                            framesetter: speechFramesetter,
                            range: forcedRange,
                            width: Layout.speechColumnWidth
                        )
                        let sliceHeight = max(leftColumnHeight, forcedSpeechHeight)
                        let slice = TurnSlice(
                            segmentIndex: segmentIndex,
                            isContinuation: isContinuation,
                            speakerAttr: speakerAttr,
                            speakerHeight: speakerHeight,
                            speakerYOffset: speakerYOffset,
                            timecodeAttr: sliceTimecodeAttr,
                            timecodeHeight: sliceTimecodeHeight,
                            speechFramesetter: speechFramesetter,
                            speechRange: forcedRange,
                            speechHeight: forcedSpeechHeight,
                            yFromTop: currentY,
                            height: sliceHeight
                        )
                        pages[pages.count - 1].slices.append(slice)
                        currentLocation += forcedLength
                        if currentLocation < speechLength {
                            pages.append(PageLayout())
                            currentY = pageTopY
                        } else {
                            currentY += sliceHeight + Layout.turnSpacing
                        }
                        continue
                    }
                }

                let sliceRange = CFRange(location: currentLocation, length: visibleRange.length)
                let sliceSpeechHeight = measureHeight(
                    framesetter: speechFramesetter,
                    range: sliceRange,
                    width: Layout.speechColumnWidth
                )
                let sliceHeight = max(leftColumnHeight, sliceSpeechHeight)
                let slice = TurnSlice(
                    segmentIndex: segmentIndex,
                    isContinuation: isContinuation,
                    speakerAttr: speakerAttr,
                    speakerHeight: speakerHeight,
                    speakerYOffset: speakerYOffset,
                    timecodeAttr: sliceTimecodeAttr,
                    timecodeHeight: sliceTimecodeHeight,
                    speechFramesetter: speechFramesetter,
                    speechRange: sliceRange,
                    speechHeight: sliceSpeechHeight,
                    yFromTop: currentY,
                    height: sliceHeight
                )
                pages[pages.count - 1].slices.append(slice)
                currentLocation += visibleRange.length

                if currentLocation < speechLength {
                    pages.append(PageLayout())
                    currentY = pageTopY
                } else {
                    currentY += sliceHeight + Layout.turnSpacing
                }
            }
        }

        return pages
    }

    // MARK: - Drawing

    private static func drawRunningHeader(
        in context: CGContext,
        pageIndex: Int,
        displayTitle: String,
        language: ResolvedInterfaceLanguage,
        brandMarkBars: [[Double]],
        fonts: FontSet,
        palette: Palette
    ) {
        let markRect = cgRect(
            x: Layout.horizontalMargin,
            yFromTop: Layout.topMargin,
            width: Layout.brandMarkSize,
            height: Layout.brandMarkSize
        )
        drawBrandMark(bars: brandMarkBars, in: markRect, color: palette.brandMarkInk, context: context)

        let baselineY = markRect.midY - CTFontGetCapHeight(fonts.brand) / 2

        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)

        let brandAttr = NSAttributedString(
            string: "Pisa",
            attributes: [
                fontKey: fonts.brand,
                colorKey: palette.ink,
            ]
        )
        let brandLine = CTLineCreateWithAttributedString(brandAttr)
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(
            x: Layout.horizontalMargin + Layout.brandMarkSize + Layout.brandGap,
            y: baselineY
        )
        CTLineDraw(brandLine, context)
        context.restoreGState()

        let rightText = pageIndex == 0 ? PisaL10n.tr("Расшифровка встречи", language: language) : displayTitle
        let rightAttrs: [NSAttributedString.Key: Any] = [
            fontKey: fonts.headerRight,
            colorKey: palette.headerRightInk,
        ]
        let fullRightLine = CTLineCreateWithAttributedString(NSAttributedString(string: rightText, attributes: rightAttrs))
        let drawnRightLine: CTLine
        if pageIndex > 0,
           CTLineGetTypographicBounds(fullRightLine, nil, nil, nil) > Double(Layout.headerTitleMaxWidth) {
            let ellipsisLine = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: rightAttrs))
            drawnRightLine = CTLineCreateTruncatedLine(
                fullRightLine,
                Double(Layout.headerTitleMaxWidth),
                .end,
                ellipsisLine
            ) ?? fullRightLine
        } else {
            drawnRightLine = fullRightLine
        }

        let rightWidth = CGFloat(CTLineGetTypographicBounds(drawnRightLine, nil, nil, nil))
        let rightX = Layout.pageWidth - Layout.horizontalMargin - rightWidth
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rightX, y: baselineY)
        CTLineDraw(drawnRightLine, context)
        context.restoreGState()

        drawHairline(
            in: context,
            yFromBottom: Layout.pageHeight - Layout.headerHairlineYFromTop,
            color: palette.hairline
        )
    }

    private static func drawBrandMark(
        bars: [[Double]],
        in rect: CGRect,
        color: CGColor,
        context: CGContext
    ) {
        let validBars = bars.filter { $0.count >= 4 && $0[2] > 0 && $0[3] > 0 }
        guard !validBars.isEmpty else { return }

        let minX = validBars.map { $0[0] }.min() ?? 222
        let maxX = validBars.map { $0[0] + $0[2] }.max() ?? 802
        let minY = validBars.map { $0[1] }.min() ?? 210
        let maxY = validBars.map { $0[1] + $0[3] }.max() ?? 810

        let spanX = max(maxX - minX, 1)
        let spanY = max(maxY - minY, 1)
        let scale = rect.width / CGFloat(max(spanX, spanY))
        let xOffset = (rect.width - CGFloat(spanX) * scale) / 2
        let yOffset = (rect.height - CGFloat(spanY) * scale) / 2

        context.saveGState()
        context.setFillColor(color)
        for bar in validBars {
            let bx = rect.minX + xOffset + CGFloat(bar[0] - minX) * scale
            let by = rect.minY + yOffset + CGFloat(bar[1] - minY) * scale
            let bw = CGFloat(bar[2]) * scale
            let bh = CGFloat(bar[3]) * scale
            let radius = min(bw / 2, bh / 2)
            let pillPath = CGPath(
                roundedRect: CGRect(x: bx, y: by, width: bw, height: bh),
                cornerWidth: radius,
                cornerHeight: radius,
                transform: nil
            )
            context.addPath(pillPath)
        }
        context.fillPath()
        context.restoreGState()
    }

    private static func drawTitleBlock(
        in context: CGContext,
        titleFramesetter: CTFramesetter,
        titleLength: Int,
        titleHeight: CGFloat,
        metadataFramesetter: CTFramesetter,
        metadataLength: Int,
        metadataHeight: CGFloat,
        dividerYFromTop: CGFloat,
        palette: Palette
    ) {
        let titleRect = cgRect(
            x: Layout.horizontalMargin,
            yFromTop: Layout.contentTopYFromTop,
            width: Layout.contentWidth,
            height: titleHeight + 4
        )
        drawFrame(
            framesetter: titleFramesetter,
            range: CFRange(location: 0, length: titleLength),
            in: titleRect,
            context: context
        )

        let metadataYFromTop = Layout.contentTopYFromTop + titleHeight + Layout.titleBottomGap
        let metadataRect = cgRect(
            x: Layout.horizontalMargin,
            yFromTop: metadataYFromTop,
            width: Layout.contentWidth,
            height: metadataHeight + 4
        )
        drawFrame(
            framesetter: metadataFramesetter,
            range: CFRange(location: 0, length: metadataLength),
            in: metadataRect,
            context: context
        )

        drawHairline(
            in: context,
            yFromBottom: Layout.pageHeight - dividerYFromTop,
            color: palette.titleDivider
        )
    }

    private static func drawTurnSlice(_ slice: TurnSlice, in context: CGContext) {
        let speakerYFromTop = slice.yFromTop + slice.speakerYOffset
        let speakerFramesetter = CTFramesetterCreateWithAttributedString(slice.speakerAttr)
        let speakerRect = cgRect(
            x: Layout.horizontalMargin,
            yFromTop: speakerYFromTop,
            width: Layout.speakerColumnWidth,
            height: slice.speakerHeight + 4
        )
        drawFrame(
            framesetter: speakerFramesetter,
            range: CFRange(location: 0, length: slice.speakerAttr.length),
            in: speakerRect,
            context: context
        )

        if let timecodeAttr = slice.timecodeAttr {
            let timecodeYFromTop = speakerYFromTop + slice.speakerHeight + Layout.speakerTimecodeGap
            let timecodeFramesetter = CTFramesetterCreateWithAttributedString(timecodeAttr)
            let timecodeRect = cgRect(
                x: Layout.horizontalMargin,
                yFromTop: timecodeYFromTop,
                width: Layout.speakerColumnWidth,
                height: slice.timecodeHeight + 4
            )
            drawFrame(
                framesetter: timecodeFramesetter,
                range: CFRange(location: 0, length: timecodeAttr.length),
                in: timecodeRect,
                context: context
            )
        }

        let speechRect = cgRect(
            x: Layout.speechColumnX,
            yFromTop: slice.yFromTop,
            width: Layout.speechColumnWidth,
            height: slice.speechHeight + 4
        )
        drawFrame(
            framesetter: slice.speechFramesetter,
            range: slice.speechRange,
            in: speechRect,
            context: context
        )
    }

    private static func drawRunningFooter(
        in context: CGContext,
        pageIndex: Int,
        totalPages: Int,
        fonts: FontSet,
        palette: Palette
    ) {
        drawHairline(
            in: context,
            yFromBottom: Layout.footerHairlineYFromBottom,
            color: palette.hairline
        )

        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let label = "\(pageIndex + 1) / \(totalPages)"
        let footerLine = CTLineCreateWithAttributedString(
            NSAttributedString(
                string: label,
                attributes: [
                    fontKey: fonts.footer,
                    colorKey: palette.mutedInk,
                ]
            )
        )
        let width = CGFloat(CTLineGetTypographicBounds(footerLine, nil, nil, nil))
        let x = (Layout.pageWidth - width) / 2
        let baselineY = Layout.bottomMargin + (Layout.footerTextHeight - CTFontGetCapHeight(fonts.footer)) / 2

        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(footerLine, context)
        context.restoreGState()
    }

    private static func drawHairline(in context: CGContext, yFromBottom: CGFloat, color: CGColor) {
        context.saveGState()
        context.setStrokeColor(color)
        context.setLineWidth(Layout.hairlineWidth)
        context.move(to: CGPoint(x: Layout.horizontalMargin, y: yFromBottom))
        context.addLine(to: CGPoint(x: Layout.pageWidth - Layout.horizontalMargin, y: yFromBottom))
        context.strokePath()
        context.restoreGState()
    }

    private static func drawFrame(
        framesetter: CTFramesetter,
        range: CFRange,
        in rect: CGRect,
        context: CGContext
    ) {
        context.saveGState()
        context.textMatrix = .identity
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, range, path, nil)
        CTFrameDraw(frame, context)
        context.restoreGState()
    }

    // MARK: - Attributed Strings & Formatting

    private static func makeTitleAttributedString(
        _ title: String,
        fonts: FontSet,
        palette: Palette
    ) -> NSAttributedString {
        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let paragraphKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)

        return NSAttributedString(
            string: title,
            attributes: [
                fontKey: fonts.title,
                colorKey: palette.ink,
                paragraphKey: makeParagraphStyle(lineHeight: 24.4),
            ]
        )
    }

    private static func makeMetadataAttributedString(
        meeting: Meeting,
        calendar: Calendar,
        locale: Locale,
        fonts: FontSet,
        palette: Palette
    ) -> NSAttributedString {
        let language = ResolvedInterfaceLanguage(locale: locale)
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = language == .english ? "MMMM d, yyyy, HH:mm" : "d MMMM yyyy, HH:mm"

        var parts: [String] = [typographicText(formatter.string(from: meeting.date))]

        if meeting.duration.isFinite, meeting.duration > 0 {
            let secUnit = language == .english ? "sec" : "сек"
            let durationLabel = meeting.duration >= 60
                ? sidebarDuration(meeting.duration, language: language)
                : "\(max(1, Int(meeting.duration.rounded()))) \(secUnit)"
            parts.append(durationLabel)
        }

        let speakerCount = meeting.speakers.count
        if speakerCount > 0 {
            parts.append(PisaL10n.participantCount(speakerCount, language: language))
        }

        let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let paragraphKey = NSAttributedString.Key(kCTParagraphStyleAttributeName as String)
        let paragraph = makeParagraphStyle()

        let textAttrs: [NSAttributedString.Key: Any] = [
            fontKey: fonts.metadata,
            colorKey: palette.metaInk,
            paragraphKey: paragraph,
        ]
        let dotAttrs: [NSAttributedString.Key: Any] = [
            fontKey: fonts.metadata,
            colorKey: palette.metaDotInk,
            paragraphKey: paragraph,
        ]

        let result = NSMutableAttributedString()
        for (index, part) in parts.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(string: " · ", attributes: dotAttrs))
            }
            result.append(NSAttributedString(string: part, attributes: textAttrs))
        }
        return result
    }

    private static func singleLine(_ value: String) -> String {
        value
            .components(separatedBy: CharacterSet.newlines.union(.controlCharacters))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - CoreText Helpers

    private static func cgRect(x: CGFloat, yFromTop: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: x, y: Layout.pageHeight - yFromTop - height, width: width, height: height)
    }

    private static func measureHeight(
        framesetter: CTFramesetter,
        range: CFRange = CFRange(location: 0, length: 0),
        width: CGFloat
    ) -> CGFloat {
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            range,
            nil,
            CGSize(width: width, height: .greatestFiniteMagnitude),
            nil
        )
        return ceil(suggested.height)
    }

    private static func firstBaselineOffsetFromTop(
        framesetter: CTFramesetter,
        range: CFRange,
        width: CGFloat,
        height: CGFloat
    ) -> CGFloat {
        let rect = CGRect(x: 0, y: 0, width: width, height: max(1, height))
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, range, path, nil)
        let lines = CTFrameGetLines(frame) as NSArray
        guard lines.count > 0 else { return 0 }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 1), &origin)
        return rect.height - origin.y
    }

    private static func regularSystemFont(size: CGFloat) -> CTFont {
        if let font = CTFontCreateUIFontForLanguage(.system, size, nil) {
            return font
        }
        return CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
    }

    private static func semiboldSystemFont(size: CGFloat) -> CTFont {
        if let base = CTFontCreateUIFontForLanguage(.system, size, nil) {
            let baseDescriptor = CTFontCopyFontDescriptor(base)
            let traits: [CFString: Any] = [kCTFontWeightTrait: 0.23]
            let attributes: [CFString: Any] = [kCTFontTraitsAttribute: traits]
            let descriptor = CTFontDescriptorCreateCopyWithAttributes(baseDescriptor, attributes as CFDictionary)
            return CTFontCreateWithFontDescriptor(descriptor, size, nil)
        }
        if let emphasized = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil) {
            return emphasized
        }
        return CTFontCreateWithName("HelveticaNeue-Medium" as CFString, size, nil)
    }

    private static func monoFont(size: CGFloat) -> CTFont {
        let candidate = CTFontCreateWithName("SFMono-Regular" as CFString, size, nil)
        let base: CTFont
        if (CTFontCopyPostScriptName(candidate) as String) == "SFMono-Regular" {
            base = candidate
        } else if let fixed = CTFontCreateUIFontForLanguage(.userFixedPitch, size, nil) {
            base = fixed
        } else {
            base = candidate
        }
        let feature: [CFString: Any] = [
            kCTFontFeatureTypeIdentifierKey: kNumberSpacingType,
            kCTFontFeatureSelectorIdentifierKey: kMonospacedNumbersSelector,
        ]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base),
            [kCTFontFeatureSettingsAttribute: [feature]] as CFDictionary
        )
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    private static func makeParagraphStyle(
        lineHeight: CGFloat? = nil,
        alignment: CTTextAlignment = .left,
        lineBreakMode: CTLineBreakMode = .byWordWrapping
    ) -> CTParagraphStyle {
        var align = alignment
        var wrap = lineBreakMode
        var minLH = lineHeight ?? 0
        var maxLH = lineHeight ?? 0
        return withUnsafePointer(to: &align) { alignPtr in
            withUnsafePointer(to: &wrap) { wrapPtr in
                withUnsafePointer(to: &minLH) { minPtr in
                    withUnsafePointer(to: &maxLH) { maxPtr in
                        var settings: [CTParagraphStyleSetting] = [
                            CTParagraphStyleSetting(
                                spec: .alignment,
                                valueSize: MemoryLayout<CTTextAlignment>.size,
                                value: alignPtr
                            ),
                            CTParagraphStyleSetting(
                                spec: .lineBreakMode,
                                valueSize: MemoryLayout<CTLineBreakMode>.size,
                                value: wrapPtr
                            ),
                        ]
                        if lineHeight != nil {
                            settings.append(CTParagraphStyleSetting(
                                spec: .minimumLineHeight,
                                valueSize: MemoryLayout<CGFloat>.size,
                                value: minPtr
                            ))
                            settings.append(CTParagraphStyleSetting(
                                spec: .maximumLineHeight,
                                valueSize: MemoryLayout<CGFloat>.size,
                                value: maxPtr
                            ))
                        }
                        return CTParagraphStyleCreate(settings, settings.count)
                    }
                }
            }
        }
    }
}
