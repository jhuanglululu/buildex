# Worktrees: conflicts and merging

A worktree records, for each cell it changed, its block and the `main` block at the time it first wrote the cell, or after the last merge (the base). Cells it has not written show live `main`. Names are 1 to 32 of `a-z`, `0-9`, `_`, `-`, starting with a letter or digit; `main` is reserved.

The main agent resolves conflicts. An agent working inside a worktree reports to it instead of merging on its own.

## What a conflict is

- Between a worktree and `main`: a cell the worktree wrote where `main` now differs from both the recorded base and the worktree's block.
- Between two worktrees: a cell both wrote with different blocks.

`buildex worktree conflicts A B` lists them; either side may be `main`. Check before merging, and between worktrees that may overlap.

```
$ buildex worktree conflicts main roof-a
2 cells in box 300 0 300 .. 302 0 302
x    y  z    base  main                      roof-a
300  0  300  air   oak_stairs[facing=south]  stone
302  0  302  air   oak_stairs[facing=west]   stone

$ buildex worktree conflicts roof-a roof-b
4 cells in box 301 0 301 .. 302 0 302
x    y  z    roof-a  roof-b
301  0  301  stone   oak_stairs[facing=north,half=bottom,shape=straight,waterlogged=false]
...
```

## Resolving

Resolve each conflict in one of three ways, then merge:

- **yield**: `buildex worktree yield NAME OTHER [--box ... | --region NAME]` drops NAME's change at the cells that conflict with OTHER (`main` or another worktree), so OTHER's block stays. It is one checkpoint of kind `yield` on NAME, which `undo --worktree NAME` reverses.
- **edit**: run a script on the worktree that fixes those cells.
- **sync**: `buildex worktree sync NAME` accepts current `main` as the base at every conflicting cell. The worktree keeps its blocks, so the merge will write them over the newer `main` blocks. It is not a checkpoint and cannot be undone.

To combine two worktrees, check `conflicts A B`, make one yield to the other where they overlap (or edit), then merge each.

## Merging

`buildex worktree merge NAME` writes the worktree to `main` as one checkpoint of kind `merge`: `main cp-8  merged roof-a  placed 8`. With any conflict against `main` it writes nothing, lists the conflicts and exits 1.

- Undoing the merge checkpoint on `main` un-merges it.
- To change something after a merge, keep working in the same worktree and merge again. The merge made its blocks the new base, so only cells that something else changed on `main` since then conflict, and the second merge writes only what differs.
- Undoing a checkpoint of the worktree from before the merge works too: the worktree shows the earlier blocks, and the next merge takes them to `main`.
- Merging takes blocks, not regions. What a script saved on the worktree stays there as `gate+roof-a` until the worktree is removed. Run the script on `main` after the merge (`--preview` is enough) to have its regions there.
- A merged worktree is kept, and `worktree list` shows `merged at main cp-N` until that merge is undone or the worktree gets a new checkpoint.
- `buildex worktree create NAME...` creates several at once; if one of the names is taken, none is created.
- `buildex worktree remove NAME...` deletes worktrees, their history and the regions scripts saved on them. `--merged` picks every worktree that is merged or has no cells. A worktree with cells that is not merged needs `--force`. If any target is unknown or needs `--force`, nothing is removed.
