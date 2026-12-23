// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import OSLog

public extension Actions {
  struct ApplyUIEvents<S: Sequence & Sendable>: Action where S.Element == UIEvent {
    public var uiEvents: S

    public init(
      uiEvents: S,
    ) {
      self.uiEvents = uiEvents
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      var updates = State.Updates()

      func modeUpdated() {
        updates.isModeUpdated = true
      }

      func titleUpdated() {
        updates.isTitleUpdated = true
      }

      func appearanceUpdated() {
        if !updates.isAppearanceUpdated {
          updates.isAppearanceUpdated = true
        }
      }

      func cursorUpdated(oldCursor: Cursor? = nil) {
        state.cursorUpdated(from: oldCursor, updates: &updates)
      }

      func updatedLayout(forGridWithID gridID: Grid.ID) {
        updates.updatedLayoutGridIDs.insert(gridID)
      }

      func viewportUpdated(forGridWithID gridID: Grid.ID) {
        updates.updatedViewportGridIDs.insert(gridID)
      }

      func mergeGridUpdate(_ gridUpdate: Grid.UpdateResult, forGridWithID gridID: Grid.ID) {
        updates.merge(gridUpdate, forGridWithID: gridID)
      }

      func apply(update: Grid.Update, toGridWithID gridID: Grid.ID) {
        state.apply(update, toGridWithID: gridID, updates: &updates)
      }

      func isBusyUpdated() {
        updates.isBusyUpdated = true
      }

      func commandLineChunks(raw: Value) throws -> [TextChunk] {
        guard case let .array(chunks) = raw else {
          throw Failure("invalid cmdline block line", raw)
        }
        return try chunks.map(TextChunk.init(raw:))
      }

      func updateMessages(_ update: (inout Messages) throws -> Void) {
        let status = state.status
        do {
          try update(&state.messages)
        } catch {
          handleError(error)
        }
        updates.isStatusUpdated = updates.isStatusUpdated || state.status != status
      }

      var needsCommandLineLayout = false
      var needsMessagesLayout = false
      var lastUIEvent: UIEvent?

      for uiEvent in uiEvents {
        switch uiEvent {
        case let .setTitle(batch):
          for params in batch {
            state.title = params.title
          }
          titleUpdated()

        case let .modeInfoSet(batch):
          do {
            for params in batch {
              state.modeInfo = try ModeInfo(
                enabled: params.enabled,
                cursorStyles: params.cursorStyles
                  .map(CursorStyle.init(raw:)),
              )
            }
          } catch {
            handleError(error)
          }
          cursorUpdated()

        case let .optionSet(batch):
          for params in batch {
            state.rawOptions.updateValue(
              params.value,
              forKey: params.name,
              insertingAt: state.rawOptions.count,
            )
            if params.name == UIOption.extCmdline.rawValue, state.commandLine.isVisible, params.value == .boolean(false) {
              state.commandLine = .init()
              needsCommandLineLayout = true
            }
            if params.name == UIOption.extMessages.rawValue, params.value == .boolean(false) {
              updateMessages { $0 = .init() }
              needsMessagesLayout = true
            }
          }
          updates.isRawOptionsUpdated = true

        case let .modeChange(batch):
          for params in batch {
            state.mode = .init(
              name: params.mode,
              cursorStyleIndex: params.modeIDX,
            )
          }
          modeUpdated()

          if state.cursor != nil {
            cursorUpdated()
          }

        case let .defaultColorsSet(batch):
          // Acted on only when the colours differ: Neovim re-emits
          // default_colors_set unchanged, and reacting reshapes every grid.
          var didChangeDefaultColors = false
          for params in batch {
            let foregroundColor = Color(rgb: params.rgbFg)
            let backgroundColor = Color(rgb: params.rgbBg)
            let specialColor = Color(rgb: params.rgbSp)

            guard
              foregroundColor != state.appearance.defaultForegroundColor
              || backgroundColor != state.appearance.defaultBackgroundColor
              || specialColor != state.appearance.defaultSpecialColor
            else {
              continue
            }

            state.appearance.defaultForegroundColor = foregroundColor
            state.appearance.defaultBackgroundColor = backgroundColor
            state.appearance.defaultSpecialColor = specialColor
            didChangeDefaultColors = true
          }

          if didChangeDefaultColors {
            state.flushDrawRuns()
            appearanceUpdated()
          }

        case let .gridResize(batch):
          for params in batch {
            let size = IntegerSize(
              columnsCount: params.width,
              rowsCount: params.height,
            )
            if params.grid == Grid.OuterID, state.applyPendingFont(where: { $0.outerGridSize == size }) {
              updates.isFontUpdated = true
            }
            if
              state.grids[params.grid]?.size != size
            {
              let font = state.font
              let appearance = state.appearance
              if state.grids[params.grid] == nil {
                let cells = TwoDimensionalArray(
                  size: size,
                  repeatingElement: Cell.whitespace,
                )
                let layout = GridLayout(cells: cells)
                state.grids[params.grid] = .init(
                  id: params.grid,
                  layout: layout,
                  drawRuns: .init(
                    layout: layout,
                    font: font,
                    appearance: appearance,
                  ),
                  associatedWindow: nil,
                  isHidden: false,
                )
              }

              func isCutOff(_ cursor: Cursor) -> Bool {
                cursor.gridID == params.grid
                  && (cursor.position.column >= size.columnsCount || cursor.position.row >= size.rowsCount)
              }
              if let cursor = state.neovimCursor, isCutOff(cursor) {
                state.neovimCursor = nil
              }
              if let cursor = state.cursor, isCutOff(cursor) {
                state.cursor = nil

                cursorUpdated(oldCursor: cursor)
              }
              if params.grid == Grid.OuterID {
                needsCommandLineLayout = needsCommandLineLayout || state.commandLine.isVisible
                needsMessagesLayout = true
              }

              updatedLayout(forGridWithID: params.grid)
              apply(update: .resize(size), toGridWithID: params.grid)
              updates.gridScrolls.formUnion([params.grid: .discontinuous])
            }

            let parent = state.gridsHierarchy.allNodes[params.grid]?.parent ?? Grid.OuterID
            state.gridsHierarchy.addNode(id: params.grid, parent: parent)
          }
          updates.isGridsHierarchyUpdated = true

        case let .gridScroll(batch):
          for params in batch {
            let rectangle = IntegerRectangle(
              origin: .init(column: params.left, row: params.top),
              size: .init(columnsCount: params.right - params.left, rowsCount: params.bot - params.top),
            )
            let offset = IntegerSize(
              columnsCount: params.cols,
              rowsCount: params.rows,
            )

            apply(
              update: .scroll(rectangle: rectangle, offset: offset),
              toGridWithID: params.grid,
            )
            updates.gridScrolls.formUnion([
              params.grid: params.cols == 0 ? .init(rectangle: rectangle, rowsCount: params.rows) : .discontinuous,
            ])
          }

        case let .gridClear(batch):
          for params in batch {
            apply(update: .clear, toGridWithID: params.grid)
            updates.gridScrolls.formUnion([params.grid: .discontinuous])
          }

        case let .gridDestroy(batch):
          for params in batch {
            if state.grids.removeValue(forKey: params.grid) != nil {
              updates.destroyedGridIDs.insert(params.grid)
            }
            state.viewports.removeValue(forKey: params.grid)
            state.viewportMargins.removeValue(forKey: params.grid)
            viewportUpdated(forGridWithID: params.grid)

            state.gridsHierarchy.removeNode(id: params.grid)
          }
          updates.isGridsHierarchyUpdated = true

        case let .gridCursorGoto(batch):
          for params in batch {
            let oldCursor = state.cursor

            let cursorPosition = IntegerPoint(
              column: params.col,
              row: params.row,
            )
            let cursor = Cursor(
              gridID: params.grid,
              position: cursorPosition,
            )
            state.neovimCursor = cursor
            guard !state.commandLine.isVisible else {
              continue
            }
            state.cursor = cursor

            cursorUpdated(oldCursor: oldCursor)
          }

        case let .winPos(batch):
          for params in batch {
            let origin = IntegerPoint(column: params.startcol, row: params.startrow)
            let size = IntegerSize(
              columnsCount: params.width,
              rowsCount: params.height,
            )

            guard
              state
                .grids[params.grid] != nil
            else {
              logger.error("winPos UI event: Grid \(params.grid) doesn't exist or destroyed")
              continue
            }

            state.grids[params.grid]?.associatedWindow = .plain(
              .init(
                id: params.windowID,
                origin: origin,
                size: size,
              ),
            )
            state.grids[params.grid]?.isHidden = false

            state.gridsHierarchy.addNode(id: params.grid, parent: Grid.OuterID)

            updatedLayout(forGridWithID: params.grid)
          }
          updates.isGridsHierarchyUpdated = true
          needsMessagesLayout = true

        case let .winFloatPos(batch):
          for params in batch {
            guard
              state
                .grids[params.grid] != nil
            else {
              logger.error("winFloatPos UI event: Grid \(params.grid) doesn't exist or destroyed")
              continue
            }

            state.grids[params.grid]?.associatedWindow = .floating(
              .init(
                id: params.windowID,
                anchorGridID: params.anchorGrid,
                screenRow: params.screenRow,
                screenColumn: params.screenCol,
                isFocusable: params.mouseEnabled,
                zIndex: params.zindex,
                compositingIndex: params.compindex,
              ),
            )
            state.grids[params.grid]?.isHidden = false

            state.gridsHierarchy.addNode(id: params.grid, parent: params.anchorGrid)

            updatedLayout(forGridWithID: params.grid)
          }
          updates.isGridsHierarchyUpdated = true

        case let .winHide(batch):
          for params in batch {
            if state.grids[params.grid] == nil {
              logger.error("winHide UI event: grid \(params.grid) doesn't exist or destroyed")
              continue
            }

            state.grids[params.grid]?.isHidden = true

            state.gridsHierarchy.removeNode(id: params.grid)

            updatedLayout(forGridWithID: params.grid)
          }
          updates.isGridsHierarchyUpdated = true

        case let .winClose(batch):
          for params in batch {
            if state.grids[params.grid] == nil {
              logger.error("winClose UI event: Grid \(params.grid) doesn't exist or destroyed")
              continue
            }
            state.grids[params.grid]?.associatedWindow = nil
            state.viewports.removeValue(forKey: params.grid)
            state.viewportMargins.removeValue(forKey: params.grid)

            state.gridsHierarchy.removeNode(id: params.grid)

            updatedLayout(forGridWithID: params.grid)
            viewportUpdated(forGridWithID: params.grid)
          }
          updates.isGridsHierarchyUpdated = true

        case let .msgSetPos(batch):
          for params in batch {
            guard
              state
                .grids[params.grid] != nil
            else {
              logger.error("msgSetPos UI event: Grid \(params.grid) doesn't exist or destroyed")
              continue
            }

            // Nvim hides the message grid by repositioning it at or past the
            // last screen row rather than sending a dedicated hide event.
            if params.row >= (state.outerGrid?.rowsCount ?? 0) {
              state.grids[params.grid]?.isHidden = true

              state.gridsHierarchy.removeNode(id: params.grid)
            } else {
              // No real window backs the message grid, so borrow the "current
              // window" reference; nothing reads FloatingWindow.id for it.
              state.grids[params.grid]?.associatedWindow = .floating(
                .init(
                  id: .current,
                  anchorGridID: Grid.OuterID,
                  screenRow: params.row,
                  screenColumn: 0,
                  isFocusable: false,
                  zIndex: params.zindex,
                  compositingIndex: params.compindex,
                  messageSeparator: params.scrolled && params.row > 0 ? params.sepChar : nil,
                ),
              )
              state.grids[params.grid]?.isHidden = false

              state.gridsHierarchy.addNode(id: params.grid, parent: Grid.OuterID)
            }

            updatedLayout(forGridWithID: params.grid)
          }
          updates.isGridsHierarchyUpdated = true

        case let .winViewport(batch):
          for params in batch {
            // Another line count means an edit or another buffer, not a scroll.
            if
              params.scrollDelta != 0,
              let previous = state.viewports[params.grid],
              previous.windowID == params.windowID,
              previous.lineCount == params.lineCount
            {
              updates.viewportScrolls[params.grid, default: 0] += params.scrollDelta
            }
            state.viewports[params.grid] = .init(
              windowID: params.windowID,
              topLine: params.topline,
              bottomLine: params.botline,
              cursorLine: params.curline,
              cursorColumn: params.curcol,
              lineCount: params.lineCount,
              scrollDelta: params.scrollDelta,
            )
            viewportUpdated(forGridWithID: params.grid)
          }

        case let .winViewportMargins(batch):
          for params in batch {
            state.viewportMargins[params.grid] = .init(
              windowID: params.windowID,
              top: params.top,
              bottom: params.bottom,
              left: params.left,
              right: params.right,
            )
            viewportUpdated(forGridWithID: params.grid)
          }

        case let .tablineUpdate(batch):
          for params in batch {
            do {
              let tabline = try Tabline(params)
              updates.tabline.formUnion(tabline.updates(since: state.tabline))
              state.tabline = tabline
            } catch {
              handleError(error)
            }
          }

        case let .cmdlineShow(batch):
          for params in batch {
            do {
              try state.commandLine.show(params)
            } catch {
              handleError(error)
            }
          }
          needsCommandLineLayout = true

        case let .cmdlinePos(batch):
          for params in batch {
            state.commandLine.levels[params.level]?.cursorOffset = params.pos
          }
          needsCommandLineLayout = true

        case let .cmdlineSpecialChar(batch):
          for params in batch {
            state.commandLine.levels[params.level]?.pendingCharacter = params.c.isEmpty ? nil : (params.c, params.shift)
          }
          needsCommandLineLayout = true

        case let .cmdlineHide(batch):
          for params in batch {
            state.commandLine.levels[params.level] = nil
          }
          if state.commandLine.levels.isEmpty {
            state.commandLine.completions = []
            if state.messages.commandLineClosed() {
              needsMessagesLayout = true
            }
          }
          needsCommandLineLayout = true

        case let .cmdlineBlockShow(batch):
          do {
            for params in batch {
              state.commandLine.blockLines = try params.lines.map(commandLineChunks(raw:))
            }
          } catch {
            handleError(error)
          }
          needsCommandLineLayout = true

        case let .cmdlineBlockAppend(batch):
          do {
            for params in batch {
              try state.commandLine.blockLines.append(params.lines.map(TextChunk.init(raw:)))
            }
          } catch {
            handleError(error)
          }
          needsCommandLineLayout = true

        case .cmdlineBlockHide:
          state.commandLine.blockLines = []
          needsCommandLineLayout = true

        case let .wildmenuShow(batch):
          for params in batch {
            state.commandLine.completions = params.items.compactMap(\.string)
            state.commandLine.selectedCompletion = -1
          }
          needsCommandLineLayout = true

        case let .wildmenuSelect(batch):
          for params in batch {
            state.commandLine.selectedCompletion = params.selected
          }
          needsCommandLineLayout = true

        case .wildmenuHide:
          state.commandLine.completions = []
          needsCommandLineLayout = true

        case let .msgShow(batch):
          for params in batch {
            do {
              if params.kind == "confirm" {
                try state.commandLine.ask(params)
              } else {
                try state.messages.show(params)
              }
            } catch {
              handleError(error)
            }
          }
          needsMessagesLayout = true

        case .msgClear:
          state.messages.clear()
          needsMessagesLayout = true

        case let .msgShowmode(batch):
          for params in batch {
            updateMessages { try $0.setMode(params.content) }
          }

        case let .msgShowcmd(batch):
          for params in batch {
            updateMessages { try $0.setPendingKeys(params.content) }
          }

        case let .msgRuler(batch):
          for params in batch {
            updateMessages { try $0.setRuler(params.content) }
          }

        case let .msgHistoryShow(batch):
          updates.messageHistory = batch.last

        case .flush:
          if state.messages.endFrame() {
            needsMessagesLayout = true
          }

        case let .restart(batch):
          for params in batch {
            state.pendingReattach = .init(address: params.listenAddr, channelConfig: params.chanConfig)
          }
          updates.isPendingReattachUpdated = true

        case let .connect(batch):
          for params in batch {
            state.pendingReattach = .init(address: params.serverAddr)
          }
          updates.isPendingReattachUpdated = true

        case let .chdir(batch):
          if let last = batch.last {
            state.workingDirectory = last.path
          }

        case .bell:
          updates.isBellRung = true

        case .visualBell:
          updates.isVisualBellRung = true

        case .busyStart:
          state.isBusy = true
          isBusyUpdated()

        case .busyStop:
          state.isBusy = false
          isBusyUpdated()

        case .mouseOn:
          state.isMouseOn = true
          updates.isMouseOnUpdated = true

        case .mouseOff:
          state.isMouseOn = false
          updates.isMouseOnUpdated = true

        case let .hlGroupSet(batch):
          // hl_attr_define's info only names groups rendered into a grid, so
          // one Nimb draws itself never resolves that way.
          for params in batch {
            guard
              let name = Appearance.ObservedHighlightName(rawValue: params.name)
            else {
              continue
            }
            state.appearance.observedHighlights[name] = params.id
            updates.updatedObservedHighlightNames.insert(name)
          }
          if state.commandLine.isVisible {
            needsCommandLineLayout = true
          }
          needsMessagesLayout = true

        case let .hlAttrDefine(batch):
          var updatedHighlightIDs = Set<Highlight.ID>()
          for params in batch {
            // Each definition carries every attribute, so it replaces the last.
            var highlight = Highlight(id: params.id)

            for (key, value) in params.rgbAttrs {
              guard case let .string(key) = key else {
                continue
              }

              switch key {
              case "foreground":
                if case let .integer(value) = value {
                  highlight.foregroundColor = .init(rgb: value)
                }

              case "background":
                if case let .integer(value) = value {
                  highlight.backgroundColor = .init(rgb: value)
                }

              case "special":
                if case let .integer(value) = value {
                  highlight.specialColor = .init(rgb: value)
                }

              case "reverse":
                if case let .boolean(value) = value {
                  highlight.isReverse = value
                }

              case "italic":
                if case let .boolean(value) = value {
                  highlight.isItalic = value
                }

              case "bold":
                if case let .boolean(value) = value {
                  highlight.isBold = value
                }

              case "strikethrough":
                if case let .boolean(value) = value {
                  highlight.decorations.isStrikethrough = value
                }

              case "underline":
                if case let .boolean(value) = value {
                  highlight.decorations.isUnderline = value
                }

              case "undercurl":
                if case let .boolean(value) = value {
                  highlight.decorations.isUndercurl = value
                }

              case "underdouble":
                if case let .boolean(value) = value {
                  highlight.decorations.isUnderdouble = value
                }

              case "underdotted":
                if case let .boolean(value) = value {
                  highlight.decorations.isUnderdotted = value
                }

              case "underdashed":
                if case let .boolean(value) = value {
                  highlight.decorations.isUnderdashed = value
                }

              case "blend":
                if case let .integer(value) = value {
                  highlight.blend = value
                }

              case "url":
                if case let .string(value) = value {
                  highlight.url = value
                }

              case "altfont",
                   "bg_indexed",
                   "blink",
                   "conceal",
                   "dim",
                   "fg_indexed",
                   "nocombine",
                   "overline",
                   "standout":
                continue

              default:
                handleError(Failure("Unknown hl attr define rgb attr key", key))
              }
            }

            state.appearance.highlights[params.id] = highlight
            updatedHighlightIDs.formUnion([params.id, -params.id])
            updates.isHighlightsUpdated = true

            for rawInfoItem in params.info {
              if
                case let .dictionary(dict) = rawInfoItem,
                case let .string(hiName) = dict["hi_name"],
                let observedHighlightName = Appearance.ObservedHighlightName(
                  rawValue: hiName,
                )
              {
                if let id = dict["id"].flatMap(\.integer) {
                  state.appearance
                    .observedHighlights[observedHighlightName] = id
                  updates.updatedObservedHighlightNames
                    .insert(observedHighlightName)
                }
              }
            }
          }

          let font = state.font
          let appearance = state.appearance
          for gridID in Array(state.grids.keys) where state.grids[gridID]!.refreshDrawRuns(
            forHighlightIDs: updatedHighlightIDs,
            font: font,
            appearance: appearance,
          ) {
            mergeGridUpdate(.needsDisplay, forGridWithID: gridID)
          }

        case let .gridLine(batch):
          // A batch touches one grid or a few, so a linear scan beats hashing.
          var lineUpdatesByGrid = [(gridID: Grid.ID, updates: [Grid.LineUpdate])]()

          gridLines: for params in batch {
            let gridID = params.grid
            let row = params.row
            let colStart = params.colStart
            let data = params.data

            // Avoid binding the grid to a local, which would make the row
            // replacement below copy the entire buffer.
            guard state.grids[gridID] != nil else {
              handleError(Failure("grid line event: Grid doesn't exist or destroyed", gridID))
              continue gridLines
            }

            let cells = measuringRenderStage("grid line expand", .gridLineExpand) {
              var cells = [Cell]()
              cells.reserveCapacity(data.runs.reduce(into: 0) { count, run in
                count += run.repeatCount ?? 1
              })
              var highlightID = 0

              for run in data.runs {
                if let runHighlightID = run.highlightID {
                  highlightID = runHighlightID
                }

                var cell: Cell
                switch run.text {
                case let .scalar(value):
                  cell = Cell(scalarValue: value, isDoubleWidth: false, highlightID: highlightID)

                case let .cluster(text):
                  cell = Cell(text: text, isDoubleWidth: false, highlightID: highlightID)
                  if text.count > 1 {
                    handleError(Failure("grid line cell text has more than one character", text))
                    cell = Cell(character: text.first, isDoubleWidth: false, highlightID: highlightID)
                  }
                }
                if !cell.hasCharacter, !cells.isEmpty {
                  cells[cells.count - 1].isDoubleWidth = true
                }
                for _ in 0 ..< (run.repeatCount ?? 1) {
                  cells.append(cell)
                }
              }
              return cells
            }
            renderStats.count(.expandedCells, by: cells.count)

            let lineUpdate = Grid.LineUpdate(originColumn: colStart, cells: cells, row: row)
            if let index = lineUpdatesByGrid.firstIndex(where: { $0.gridID == gridID }) {
              lineUpdatesByGrid[index].updates.append(lineUpdate)
            } else {
              lineUpdatesByGrid.append((gridID, [lineUpdate]))
            }
          }

          let font = state.font
          let appearance = state.appearance
          for (gridID, lineUpdates) in lineUpdatesByGrid {
            let dirtyRectangles = measuringRenderStage("grid line update", .gridLineUpdate) {
              state.grids[gridID]!.applyLineUpdates(
                lineUpdates,
                font: font,
                appearance: appearance,
              )
            }
            if !dirtyRectangles.isEmpty {
              mergeGridUpdate(.dirtyRectangles(dirtyRectangles), forGridWithID: gridID)
            }
          }

        case let .errorExit(batch):
          for params in batch {
            state.errorExitStatus = params.status
          }
          updates.isErrorExitStatusUpdated = true

        default:
          break
        }

        lastUIEvent = uiEvent
      }

      if needsCommandLineLayout {
        state.layoutCommandLine(updates: &updates)
      }
      if needsMessagesLayout {
        state.layoutMessages(updates: &updates)
      }

      updates.isFromRedrawBatch = true

      if case .flush = lastUIEvent {
        updates.needFlush = true
      }

      return updates
    }
  }
}
