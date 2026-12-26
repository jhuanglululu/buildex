package com.jhuanglululu.buildex.worktree;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.jhuanglululu.buildex.protocol.ProtocolError;
import com.jhuanglululu.buildex.world.Block;
import com.jhuanglululu.buildex.world.Captured;
import com.jhuanglululu.buildex.world.CapturedEntity;
import com.jhuanglululu.buildex.world.CellList;
import com.jhuanglululu.buildex.world.Change;
import com.jhuanglululu.buildex.world.Prepared;
import com.jhuanglululu.buildex.world.Restore;
import com.jhuanglululu.buildex.world.SectionContent;
import com.jhuanglululu.buildex.world.SectionPos;
import com.jhuanglululu.buildex.world.StateLight;
import com.jhuanglululu.buildex.world.WorldAccess;
import com.jhuanglululu.buildex.world.Write;
import com.jhuanglululu.buildex.world.WriteErrors;
import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.Iterator;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * A worktree as a world: reads show {@code main} with the overlay over it, and writes change only
 * the overlay. Its changes keep, as their block-entity bytes, the overlay entry on each side (or
 * none), so undo and redo put entries back with their bases.
 */
final class WorktreeWorld implements WorldAccess {
    private final WorldAccess main;
    private final Worktree worktree;

    WorktreeWorld(WorldAccess main, Worktree worktree) {
        this.main = main;
        this.worktree = worktree;
    }

    @Override
    public String name() {
        return main.name();
    }
    @Override
    public int minY() {
        return main.minY();
    }
    @Override
    public int maxY() {
        return main.maxY();
    }

    @Override
    public List<SectionContent> readSections(List<SectionPos> at) {
        return apply(at, main.readSections(at));
    }

    /**
     * {@code main}'s capture with the overlay over its sections. Of {@code main}'s entities it
     * keeps none of the mobs, which stand where {@code main}'s blocks let them, and none whose
     * cells (bounding box and what holds it up) the worktree changed.
     */
    @Override
    public Captured capture(List<SectionPos> at, int[] box) {
        Captured captured = main.capture(at, box);
        List<CapturedEntity> entities = new ArrayList<>();
        for (CapturedEntity entity : captured.entities()) {
            if (!entity.mob() && !changed(entity.cells()))
                entities.add(entity);
        }
        return new Captured(apply(at, captured.sections()), entities);
    }

    /** Above this many cells, {@link #changed} looks through the entries instead of the cells. */
    private static final int CELLS_LOOKED_UP = 4_096;

    /** Whether the overlay has an entry in any of {@code cells}. */
    private boolean changed(CapturedEntity.Cells cells) {
        Overlay overlay = worktree.overlay();
        if (cells.volume() > CELLS_LOOKED_UP) {
            // An entity with a very large box, such as a display; its cells are too many to look up one by one.
            return overlay
                .entries()
                .stream()
                .anyMatch(entry -> cells.contains(entry.x(), entry.y(), entry.z()));
        }
        for (int x = cells.x1(); x <= cells.x2(); x++) {
            for (int y = cells.y1(); y <= cells.y2(); y++) {
                for (int z = cells.z1(); z <= cells.z2(); z++) {
                    if (overlay.get(x, y, z) != null)
                        return true;
                }
            }
        }
        return false;
    }

    @Override
    public StateLight light(String state) {
        return main.light(state);
    }

    @Override
    public List<JsonObject> shown(List<Block> blocks) {
        return main.shown(blocks);
    }

    /**
     * {@code sections} with the overlay over them. An entry's cell shows the data {@code main}
     * gives its block when placed alone; a section without entries is the same object, so it
     * hashes as on {@code main}.
     */
    private List<SectionContent> apply(List<SectionPos> at, List<SectionContent> sections) {
        List<Map<Integer, Entry>> entries = new ArrayList<>(at.size());
        List<Block> blocks = new ArrayList<>();
        for (SectionPos position : at) {
            Map<Integer, Entry> section =
                worktree.overlay().section(position.x(), position.y(), position.z());
            entries.add(section);
            for (Entry entry : section.values())
                blocks.add(entry.block());
        }
        Iterator<JsonObject> shown =
            blocks.isEmpty() ? Collections.emptyIterator() : main.shown(blocks).iterator();
        List<SectionContent> result = new ArrayList<>(sections.size());
        for (int i = 0; i < at.size(); i++)
            result.add(apply(sections.get(i), entries.get(i), shown));
        return result;
    }

    /** {@code section} with {@code entries} over it, taking each entry's data from {@code shown} in turn. */
    private static SectionContent apply(
        SectionContent section,
        Map<Integer, Entry> entries,
        Iterator<JsonObject> shown
    ) {
        if (entries.isEmpty())
            return section;
        List<String> states = new ArrayList<>(section.states());
        Map<String, Integer> index = new HashMap<>();
        for (int i = 0; i < states.size(); i++)
            index.putIfAbsent(states.get(i), i);
        int[] cells = new int[SectionContent.CELLS];
        for (int i = 0; i < cells.length; i++)
            cells[i] = section.cell(i);
        int[] biomes = new int[SectionContent.QUARTS];
        for (int i = 0; i < biomes.length; i++)
            biomes[i] = section.biome(i);
        TreeMap<Integer, JsonElement> data = new TreeMap<>(section.data());
        for (Map.Entry<Integer, Entry> each : entries.entrySet()) {
            Block block = each.getValue().block();
            cells[each.getKey()] = index.computeIfAbsent(block.state(), state -> {
                states.add(state);
                return states.size() - 1;
            });
            data.remove(each.getKey());
            JsonObject value = shown.next();
            if (value != null)
                data.put(each.getKey(), value);
        }
        return new SectionContent(states, cells, section.biomeNames(), biomes, data);
    }

    @Override
    public Prepared prepare(Write write) {
        return main.prepare(write);
    }

    /**
     * Checks {@code reads} against what the worktree shows, then sets an entry for every cell
     * whose block differs from what it shows. A new entry's base is the block {@code main} holds.
     * When any entry changes, the worktree is no longer merged.
     */
    @Override
    public List<Change> write(Write write) {
        Prepared prepared = main.prepare(write);
        CellList cells = write.cells(), reads = write.reads();
        Overlay overlay = worktree.overlay();
        Map<Long, Block> fromMain = mainBlocks(List.of(cells, reads));
        for (int i = 0; i < reads.size(); i++) {
            if (
                !shown(overlay, fromMain, reads.x(i), reads.y(i), reads.z(i))
                    .state()
                    .equals(prepared.states().get(reads.state(i)))
            ) {
                throw WriteErrors.worldChanged(reads.position(i));
            }
        }
        List<Overlay.Edit> edits = new ArrayList<>();
        List<Change> changes = new ArrayList<>();
        for (int i = 0; i < cells.size(); i++) {
            int x = cells.x(i), y = cells.y(i), z = cells.z(i);
            Entry old = overlay.get(x, y, z);
            Block shown = old != null ? old.block() : fromMain.get(key(x, y, z));
            Block next = prepared.cells().get(i);
            if (MainBlocks.matches(shown, next))
                continue;
            Entry entry =
                old != null ? new Entry(next, old.base(), old.original()) : new Entry(next, shown);
            edits.add(new Overlay.Edit(x, y, z, entry));
            changes.add(new Change(x, y, z, shown.state(), next.state(), side(old), side(entry)));
        }
        // Cleared before the overlay changes, so a failure afterwards can leave it cleared but never wrongly set.
        if (!edits.isEmpty())
            worktree.changed();
        overlay.apply(edits);
        return changes;
    }

    /**
     * Sets each move's target side, entry or none, whatever the cell holds: nothing but undo and
     * redo changes the blocks of an overlay, so every cell still shows what its checkpoint left.
     * Merges and syncs change bases, so an entry that stays keeps the base it has now. Every
     * result is {@code RESTORED}, with the side it replaced.
     */
    @Override
    public List<Restore.Result> restore(List<Restore.Move> moves, boolean keep) {
        Overlay overlay = worktree.overlay();
        List<Overlay.Edit> edits = new ArrayList<>(moves.size());
        List<Restore.Result> results = new ArrayList<>(moves.size());
        for (Restore.Move move : moves) {
            Entry current = overlay.get(move.x(), move.y(), move.z());
            results.add(new Restore.Result(Restore.Outcome.RESTORED, move.expect(), side(current)));
            edits.add(new Overlay.Edit(move.x(), move.y(), move.z(), target(current, move)));
        }
        overlay.apply(edits);
        return results;
    }

    /** What {@code move} leaves in a cell that holds {@code current}, either one null for no entry. */
    private static Entry target(Entry current, Restore.Move move) {
        Entry target = entry(move.targetEntity());
        if (current == null)
            return target;
        if (target != null)
            return new Entry(target.block(), current.base(), current.original());
        // Without an entry the cell would show what a merge wrote to main. Until the next merge
        // takes it back there, an entry shows the block from before the worktree's change.
        Block original = current.original();
        boolean merged = original != null
            && original.state().equals(move.target())
            && !original.equals(current.base());
        return merged ? new Entry(original, current.base(), original) : null;
    }

    private static Block shown(Overlay overlay, Map<Long, Block> fromMain, int x, int y, int z) {
        Entry entry = overlay.get(x, y, z);
        return entry != null ? entry.block() : fromMain.get(key(x, y, z));
    }

    /** The {@code main} block of every listed cell that has no entry. */
    private Map<Long, Block> mainBlocks(List<CellList> lists) {
        Overlay overlay = worktree.overlay();
        MainBlocks wanted = new MainBlocks();
        for (CellList list : lists) {
            for (int i = 0; i < list.size(); i++) {
                if (overlay.get(list.x(i), list.y(i), list.z(i)) == null)
                    wanted.add(list.x(i), list.y(i), list.z(i));
            }
        }
        return wanted.read(main);
    }

    /** The overlay side of a change, as {@link Entry#write} says. */
    static byte[] side(Entry entry) {
        try {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(bytes);
            Entry.write(out, entry);
            return bytes.toByteArray();
        } catch (IOException impossible) {
            throw new UncheckedIOException(impossible);
        }
    }

    /** The entry a change side holds, or null for none. */
    static Entry entry(byte[] side) {
        if (side == null)
            throw new ProtocolError(
                "history_damaged",
                "A worktree checkpoint has no overlay data; it cannot be undone."
            );
        try {
            DataInputStream in = new DataInputStream(new ByteArrayInputStream(side));
            return Entry.read(in);
        } catch (IOException damaged) {
            throw new ProtocolError(
                "history_damaged",
                "A worktree checkpoint's overlay data cannot be read; it cannot be undone."
            );
        }
    }

    private static long key(int x, int y, int z) {
        return MainBlocks.key(x, y, z);
    }
}
