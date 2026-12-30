// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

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

      func cursorUpdated() {
        state.cursorUpdated(updates: &updates)
      }

      func mergeGridUpdate(_ gridUpdate: Grid.UpdateResult, forGridWithID gridID: Grid.ID) {
        updates.merge(gridUpdate, forGridWithID: gridID)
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
          if state.resizeGrids(batch, updates: &updates) {
            needsCommandLineLayout = needsCommandLineLayout || state.commandLine.isVisible
            needsMessagesLayout = true
          }

        case let .gridScroll(batch):
          state.scrollGrids(batch, updates: &updates)

        case let .gridClear(batch):
          state.clearGrids(batch, updates: &updates)

        case let .gridDestroy(batch):
          state.destroyGrids(batch, updates: &updates)

        case let .gridCursorGoto(batch):
          state.moveCursor(batch, updates: &updates)

        case let .winPos(batch):
          state.placeWindows(batch, updates: &updates)
          needsMessagesLayout = true

        case let .winFloatPos(batch):
          state.placeFloats(batch, updates: &updates)

        case let .winExternalPos(batch):
          state.placeExternalWindows(batch, updates: &updates)

        case let .winHide(batch):
          state.hideWindows(batch, updates: &updates)

        case let .winClose(batch):
          state.closeWindows(batch, updates: &updates)

        case let .msgSetPos(batch):
          state.placeMessageGrid(batch, updates: &updates)

        case let .winViewport(batch):
          state.updateViewports(batch, updates: &updates)

        case let .winViewportMargins(batch):
          state.updateViewportMargins(batch, updates: &updates)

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
            state.pendingReattach = .init(address: params.listenAddr, channelConfig: params.chanConfig, isRestart: true)
          }
          updates.isPendingReattachUpdated = true

        case let .connect(batch):
          for params in batch {
            state.pendingReattach = .init(
              address: params.serverAddr,
              channelConfig: ["addr": .string(params.serverAddr)],
            )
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
            state.appearance.highlights[params.id] = Highlight(
              id: params.id,
              rgbAttributes: params.rgbAttrs,
              handleError: handleError,
            )
            if let cursorLine = state.appearance.cursorLine(in: params.info) {
              state.appearance.highlights[params.id]?.cursorLine = cursorLine
            }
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

          state.refreshDrawRuns(forHighlightIDs: updatedHighlightIDs, updates: &updates)

        case let .gridLine(batch):
          // A batch touches one grid or a few, so a linear scan beats hashing.
          var lineUpdatesByGrid = [(gridID: Grid.ID, updates: [Grid.LineUpdate])]()

          gridLines: for params in batch {
            let gridID = params.grid
            let row = params.row
            let colStart = params.colStart

            // Avoid binding the grid to a local, which would make the row
            // replacement below copy the entire buffer.
            guard state.grids[gridID] != nil else {
              handleError(Failure("grid line event: Grid doesn't exist or destroyed", gridID))
              continue gridLines
            }

            let cells = measuringRenderStage("grid line expand", .gridLineExpand) {
              [Cell](params.data, handleError: handleError)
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

        case .updateMenu:
          updates.isMenuUpdated = true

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
      state.layoutExtraCursors(updates: &updates)

      updates.isFromRedrawBatch = true

      if case .flush = lastUIEvent {
        updates.needFlush = true
      }

      return updates
    }
  }
}
