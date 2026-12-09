import type { TileGrid } from "../raster/tileGrid.js";

/**
 * Tile-diff undo. A command stores before-images of tiles a stroke touched
 * plus a base "dab reapply" so redo doesn't need the raw event stream
 * (redo re-runs the recorded samples against the current grid).
 */
export interface Command {
  label: string;
  tileKeys: string[];
  before: Map<string, Uint8ClampedArray>;
  redoApply(grid: TileGrid): void;
  /** BUG-09: optional side-effect hooks so app state (the selection mask)
   *  round-trips with the pixels on undo/redo */
  onUndo?(): void;
  onRedo?(): void;
  /** optional memory estimate for the cap */
  bytes: number;
}

export class History {
  private undoStack: Command[] = [];
  private redoStack: Command[] = [];

  constructor(private maxCommands = 60) {}

  get canUndo(): boolean { return this.undoStack.length > 0; }
  get canRedo(): boolean { return this.redoStack.length > 0; }
  get depth(): number { return this.undoStack.length; }

  push(cmd: Command): void {
    this.undoStack.push(cmd);
    this.redoStack.length = 0;
    // evict oldest to bound memory; base snapshot grows but stays bounded
    while (this.undoStack.length > this.maxCommands) this.undoStack.shift();
  }

  undo(grid: TileGrid): string[] {
    const cmd = this.undoStack.pop();
    if (!cmd) return [];
    this.redoStack.push(cmd);
    const keys = grid.restoreTiles(cmd.before);
    cmd.onUndo?.(); // BUG-09: keep app state in sync with the pixels
    return keys;
  }

  redo(grid: TileGrid): string[] {
    const cmd = this.redoStack.pop();
    if (!cmd) return [];
    cmd.redoApply(grid);
    cmd.onRedo?.();
    this.undoStack.push(cmd);
    return grid.takeDirty();
  }

  clear(): void {
    this.undoStack.length = 0;
    this.redoStack.length = 0;
  }
}

/**
 * Build an undo command using a grid batch: caller wraps the render with
 * grid.beginBatch() / grid.endBatch(), and passes a deterministic redoApply
 * (re-rendering the same samples yields the same result).
 */
export function makeStrokeCommand(
  grid: TileGrid, label: string, redoApply: (grid: TileGrid) => void,
): Command | null {
  const b = grid.endBatch();
  if (!b || b.keys.length === 0) return null;
  return {
    label,
    tileKeys: b.keys,
    before: b.before,
    redoApply,
    bytes: b.keys.length * 256 * 256 * 4,
  };
}
