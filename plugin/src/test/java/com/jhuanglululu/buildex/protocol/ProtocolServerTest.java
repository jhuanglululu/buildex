package com.jhuanglululu.buildex.protocol;

import static org.junit.jupiter.api.Assertions.assertArrayEquals;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.google.gson.JsonElement;
import com.google.gson.JsonObject;
import com.google.gson.JsonParser;
import com.jhuanglululu.buildex.fake.FakeBackend;
import com.jhuanglululu.buildex.fake.FakePlayers;
import com.jhuanglululu.buildex.fake.FakeServerMain;
import java.net.URI;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HexFormat;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;
import org.java_websocket.client.WebSocketClient;
import org.java_websocket.drafts.Draft_6455;
import org.java_websocket.extensions.permessage_deflate.PerMessageDeflateExtension;
import org.java_websocket.handshake.ServerHandshake;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

/** The protocol as a client sees it on a real WebSocket, over the in-memory world. */
class ProtocolServerTest {
    private final FakeBackend backend = new FakeBackend();
    private ProtocolServer server;
    private Client client;

    /** Collects every frame: text as String, binary as byte[]. */
    private static final class Client extends WebSocketClient {
        final BlockingQueue<Object> frames = new LinkedBlockingQueue<>();
        volatile String extensions;

        Client(URI uri) {
            super(uri, new Draft_6455(new PerMessageDeflateExtension()));
        }

        @Override
        public void onOpen(ServerHandshake handshake) {
            extensions = handshake.getFieldValue("Sec-WebSocket-Extensions");
        }
        @Override
        public void onMessage(String message) {
            frames.add(message);
        }
        @Override
        public void onMessage(ByteBuffer bytes) {
            byte[] copy = new byte[bytes.remaining()];
            bytes.get(copy);
            frames.add(copy);
        }
        @Override
        public void onClose(int code, String reason, boolean remote) {}
        @Override
        public void onError(Exception failure) {}

        Object next() throws InterruptedException {
            Object frame = frames.poll(5, TimeUnit.SECONDS);
            assertNotNull(frame, "a frame within 5 s");
            return frame;
        }

        JsonObject reply() throws InterruptedException {
            Object frame = next();
            assertTrue(frame instanceof String, "a text reply");
            return JsonParser.parseString((String) frame).getAsJsonObject();
        }

        JsonObject call(String text) throws InterruptedException {
            send(text);
            return reply();
        }
    }

    @BeforeEach
    void start() throws Exception {
        server = FakeServerMain.start(backend, 0);
        client = new Client(URI.create("ws://127.0.0.1:" + server.port() + "/buildex"));
        assertTrue(client.connectBlocking(5, TimeUnit.SECONDS));
    }

    @AfterEach
    void stop() throws Exception {
        client.closeBlocking();
        server.close();
    }

    private static void assertError(JsonObject reply, Object id, String code) {
        assertEquals(JsonParser.parseString(String.valueOf(id)), reply.get("id"), reply.toString());
        assertEquals(false, reply.get("ok").getAsBoolean(), reply.toString());
        JsonObject error = reply.getAsJsonObject("error");
        assertEquals(code, error.get("code").getAsString(), reply.toString());
        assertTrue(error.get("message").getAsString().endsWith("."), reply.toString());
        assertEquals(2, error.size(), reply.toString());
        assertEquals(3, reply.size(), reply.toString());
    }

    private JsonObject hello() throws InterruptedException {
        return client.call(
            "{\"id\":1,\"op\":\"hello\",\"params\":{\"protocol\":2,\"world\":\"world\"}}"
        );
    }

    @Test
    void perMessageDeflateIsNegotiatedWhenTheClientOffersIt() throws Exception {
        assertTrue(
            client.extensions != null && client.extensions.startsWith("permessage-deflate"),
            client.extensions
        );
        // A reply large enough to be compressed arrives intact.
        hello();
        JsonObject catalog = client.call("{\"id\":2,\"op\":\"catalog\",\"params\":{}}");
        assertEquals(6, catalog.getAsJsonObject("result").getAsJsonArray("blocks").size());
    }

    @Test
    void helloSelectsTheWorldAndEveryOtherOpWaitsForIt() throws Exception {
        assertError(client.call("{\"id\":\"a\",\"op\":\"catalog\"}"), "\"a\"", "hello_required");
        assertError(
            client.call(
                "{\"id\":2,\"op\":\"hello\",\"params\":{\"protocol\":1,\"world\":\"world\"}}"
            ),
            2,
            "protocol_mismatch"
        );
        assertError(
            client.call(
                "{\"id\":3,\"op\":\"hello\",\"params\":{\"protocol\":2,\"world\":\"nether\"}}"
            ),
            3,
            "world_not_found"
        );
        assertError(
            client.call("{\"id\":4,\"op\":\"hello\",\"params\":{\"world\":\"world\"}}"),
            4,
            "invalid_params"
        );
        JsonObject reply = hello();
        assertEquals(1, reply.get("id").getAsInt());
        assertTrue(reply.get("ok").getAsBoolean());
        JsonObject result = reply.getAsJsonObject("result");
        assertEquals("0.1.0-fake", result.get("plugin_version").getAsString());
        assertEquals("26.3", result.get("minecraft_version").getAsString());
        assertEquals(
            JsonParser.parseString("{\"name\":\"world\",\"min_y\":-64,\"max_y\":319}"),
            result.get("world")
        );
        assertEquals(JsonParser.parseString("[\"world\"]"), result.get("worlds"));
        assertEquals(4096, result.getAsJsonObject("limits").get("sections_per_request").getAsInt());
    }

    @Test
    void aFrameThatIsNotARequestIsAnsweredWithAnError() throws Exception {
        assertError(client.call("{\"id\":5,"), null, "invalid_json");
        assertError(client.call("[1]"), null, "invalid_request");
        assertError(client.call("{\"op\":\"hello\"}"), null, "invalid_request");
        assertError(client.call("{\"id\":6}"), 6, "invalid_request");
        assertError(client.call("{\"id\":7,\"op\":\"rewind\",\"params\":{}}"), 7, "unknown_op");
        assertError(
            client.call("{\"id\":8,\"op\":\"hello\",\"params\":{},\"params\":{}}"),
            8,
            "invalid_json"
        );
        // The connection stays usable.
        assertTrue(hello().get("ok").getAsBoolean());
    }

    @Test
    void theCatalogIsSentOnlyWhenTheClientsHashDiffers() throws Exception {
        hello();
        JsonObject full = client
            .call("{\"id\":2,\"op\":\"catalog\",\"params\":{\"have\":\"0000\"}}")
            .getAsJsonObject("result");
        String hash = full.get("hash").getAsString();
        assertTrue(hash.matches("[0-9a-f]{32}"), hash);
        assertEquals(
            JsonParser.parseString("[\"minecraft:base\",\"minecraft:stripe_top\"]"),
            full.get("banner_patterns")
        );
        JsonObject same = client
            .call("{\"id\":3,\"op\":\"catalog\",\"params\":{\"have\":\"" + hash + "\"}}")
            .getAsJsonObject("result");
        assertEquals(
            JsonParser.parseString("{\"hash\":\"" + hash + "\",\"unchanged\":true}"),
            same
        );
    }

    @Test
    void sectionsFollowTheirReplyOneFramePerPositionInOrder() throws Exception {
        hello();
        backend.world.set(17, 64, 1, "minecraft:dirt");
        JsonObject reply = client.call(
            "{\"id\":2,\"op\":\"get_sections\",\"params\":{\"branch\":\"main\","
                + "\"at\":[[1,4,0],[0,4,0],[1,4,0],[0,-1,0]]}}"
        );
        assertEquals(JsonParser.parseString("{\"sent\":4}"), reply.get("result"), reply.toString());
        byte[][] frames = new byte[4][];
        for (int i = 0; i < 4; i++)
            frames[i] = (byte[]) client.next();
        for (byte[] frame : frames) {
            String hash = new String(frame, 0, 32, StandardCharsets.US_ASCII);
            byte[] bytes = Arrays.copyOfRange(frame, 32, frame.length);
            byte[] digest = Arrays.copyOf(MessageDigest.getInstance("SHA-256").digest(bytes), 16);
            assertEquals(HexFormat.of().formatHex(digest), hash);
            assertEquals("BXS1", new String(bytes, 0, 4, StandardCharsets.US_ASCII));
        }
        // Positions 0 and 2 are the same section; 1 is all air; 3 is all stone.
        assertArrayEquals(frames[0], frames[2]);
        assertTrue(new String(frames[0], StandardCharsets.UTF_8).contains("minecraft:dirt"));
        assertTrue(new String(frames[1], StandardCharsets.UTF_8).contains("minecraft:air"));
        assertTrue(new String(frames[3], StandardCharsets.UTF_8).contains("minecraft:stone"));
        assertError(
            client
                .call(
                    "{\"id\":3,\"op\":\"get_sections\",\"params\":{\"branch\":\"feature\",\"at\":[[0,0,0]]}}"
                ),
            3,
            "worktree_not_found"
        );
        assertError(
            client
                .call(
                    "{\"id\":4,\"op\":\"get_sections\",\"params\":{\"branch\":\"main\",\"at\":[[0,20,0]]}}"
                ),
            4,
            "outside_world"
        );
        // The smallest int has no positive counterpart, so its distance must not be taken as an int.
        assertError(
            client
                .call(
                    "{\"id\":6,\"op\":\"get_sections\",\"params\":{\"branch\":\"main\",\"at\":[[-2147483648,0,0]]}}"
                ),
            6,
            "outside_world"
        );
        String many = String.join(",", java.util.Collections.nCopies(4097, "[0,0,0]"));
        assertError(
            client.call(
                "{\"id\":5,\"op\":\"get_sections\",\"params\":{\"branch\":\"main\",\"at\":["
                    + many
                    + "]}}"
            ),
            5,
            "limit_exceeded"
        );
    }

    @Test
    void aCommitRepliesWithItsCheckpointAndAResendGetsTheSameOne() throws Exception {
        hello();
        String commit = "{\"id\":%d,\"op\":\"commit\",\"params\":{\"branch\":\"main\",\"request_id\":"
            + "\"6f1c2a3b-0000-4000-8000-000000000001\",\"kind\":\"schematic\",\"label\":\"hut.schem\",\"origin\":[10,64,0],"
            + "\"states\":[\"minecraft:stone\",\"minecraft:air\"],\"cells\":[[10,64,0,0],[10,-5,0,1]],\"reads\":[[11,64,0,1]]}}";
        JsonObject first = client.call(commit.formatted(2));
        assertTrue(first.get("ok").getAsBoolean(), first.toString());
        JsonObject checkpoint = first.getAsJsonObject("result").getAsJsonObject("checkpoint");
        assertEquals(
            JsonParser
                .parseString(
                    "{\"id\":\"cp-1\",\"branch\":\"main\",\"kind\":\"schematic\",\"label\":\"hut.schem\","
                        + "\"origin\":[10,64,0],\"time\":"
                        + checkpoint.get("time")
                        + ",\"placed\":2,\"replaced\":1,"
                        + "\"box\":[10,-5,0,10,64,0],\"palette\":{\"minecraft:air\":1,\"minecraft:stone\":1},"
                        + "\"request_id\":\"6f1c2a3b-0000-4000-8000-000000000001\"}"
                ),
            checkpoint
        );
        assertTrue(
            checkpoint
                .get("time")
                .getAsString()
                .matches("\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ"),
            checkpoint.toString()
        );
        backend.world.set(10, 64, 0, "minecraft:dirt");
        JsonObject again = client.call(commit.formatted(3));
        assertEquals(checkpoint, again.getAsJsonObject("result").getAsJsonObject("checkpoint"));
        assertEquals("minecraft:dirt", backend.world.stateAt(10, 64, 0));
        assertError(
            client.call("{\"id\":4,\"op\":\"commit\",\"params\":{\"branch\":\"main\"}}"),
            4,
            "invalid_params"
        );
    }

    @Test
    void commitsToOneWorldRunInArrivalOrder() throws Exception {
        hello();
        // Sent back to back without waiting: the last one sent is what the world holds.
        String states = "[\"minecraft:stone\",\"minecraft:dirt\",\"minecraft:oak_planks\"]";
        for (int i = 0; i < 30; i++) {
            client.send(
                "{\"id\":"
                    + (10 + i)
                    + ",\"op\":\"commit\",\"params\":{\"branch\":\"main\",\"request_id\":\""
                    + UUID.randomUUID()
                    + "\",\"kind\":\"run\",\"label\":\"a.py\",\"origin\":[0,0,0],\"states\":"
                    + states
                    + ",\"cells\":[[0,70,0,"
                    + (i % 3)
                    + "]],\"reads\":[]}}"
            );
        }
        Map<Integer, String> ids = new java.util.HashMap<>();
        for (int i = 0; i < 30; i++) {
            JsonObject reply = client.reply();
            ids.put(
                reply.get("id").getAsInt(),
                reply
                    .getAsJsonObject("result")
                    .getAsJsonObject("checkpoint")
                    .get("id")
                    .getAsString()
            );
        }
        for (int i = 0; i < 30; i++)
            assertEquals("cp-" + (i + 1), ids.get(10 + i));
        assertEquals("minecraft:oak_planks", backend.world.stateAt(0, 70, 0));
    }

    @Test
    void undoAndRedoWaitBehindTheChangesSentBeforeThem() throws Exception {
        hello();
        // Sent without waiting: each request must see the ones queued ahead of it.
        client
            .send(
                "{\"id\":2,\"op\":\"commit\",\"params\":{\"branch\":\"main\",\"request_id\":\""
                    + UUID.randomUUID()
                    + "\",\"kind\":\"run\",\"label\":\"a.py\",\"origin\":[0,0,0],\"states\":[\"minecraft:stone\"],"
                    + "\"cells\":[[0,70,0,0],[1,70,0,0]],\"reads\":[]}}"
            );
        client
            .send(
                "{\"id\":3,\"op\":\"fake_set\",\"params\":{\"at\":[1,70,0],\"state\":\"minecraft:dirt\"}}"
            );
        client
            .send(
                "{\"id\":4,\"op\":\"undo\",\"params\":{\"branch\":\"main\",\"count\":1,\"expected\":[\"cp-1\"]}}"
            );
        client.send("{\"id\":5,\"op\":\"redo\",\"params\":{\"branch\":\"main\",\"count\":1}}");
        assertTrue(client.reply().get("ok").getAsBoolean());
        assertTrue(client.reply().get("ok").getAsBoolean());
        JsonObject undo = client.reply();
        assertEquals(
            JsonParser
                .parseString(
                    "{\"undone\":[\"cp-1\"],\"restored\":2,\"overridden\":{\"items\":[{\"at\":[1,70,0],"
                        + "\"found\":\"minecraft:dirt\"}],\"total\":1},\"skipped\":{\"items\":[],\"total\":0},\"box\":[0,70,0,1,70,0]}"
                ),
            undo.get("result"),
            undo.toString()
        );
        JsonObject redo = client.reply();
        assertEquals(
            JsonParser.parseString("[\"cp-1\"]"),
            redo.getAsJsonObject("result").get("redone"),
            redo.toString()
        );
        assertEquals("minecraft:dirt", backend.world.stateAt(1, 70, 0));
        JsonObject log = client.call("{\"id\":6,\"op\":\"log\",\"params\":{\"branch\":\"main\"}}");
        assertEquals(0, log.getAsJsonObject("result").get("redoable").getAsInt(), log.toString());
        assertEquals(1, log.getAsJsonObject("result").get("total").getAsInt(), log.toString());
        assertError(
            client.call("{\"id\":7,\"op\":\"redo\",\"params\":{\"branch\":\"main\",\"count\":1}}"),
            7,
            "nothing_to_redo"
        );
    }

    @Test
    void worktreesAreCreatedListedCommittedToAndRemovedOverTheSocket() throws Exception {
        hello();
        JsonObject created =
            client.call("{\"id\":2,\"op\":\"worktree_create\",\"params\":{\"name\":\"wall\"}}");
        assertEquals(
            JsonParser.parseString(
                "{\"worktree\":{\"name\":\"wall\",\"checkpoints\":0,\"cells\":0,\"box\":null,"
                    + "\"merged_at\":null}}"
            ),
            created.get("result"),
            created.toString()
        );
        JsonObject commit = client.call(
            "{\"id\":3,\"op\":\"commit\",\"params\":{\"branch\":\"wall\",\"request_id\":\""
                + UUID.randomUUID()
                + "\",\"kind\":\"run\",\"label\":\"a.py\",\"origin\":[0,0,0],"
                + "\"states\":[\"minecraft:stone\"],\"cells\":[[0,70,0,0]],\"reads\":[]}}"
        );
        assertEquals(
            "cp-1",
            commit.getAsJsonObject("result").getAsJsonObject("checkpoint").get("id").getAsString(),
            commit.toString()
        );
        assertEquals("minecraft:air", backend.world.stateAt(0, 70, 0));
        JsonObject sections = client.call(
            "{\"id\":4,\"op\":\"get_sections\",\"params\":{\"branch\":\"wall\",\"at\":[[0,4,0]]}}"
        );
        assertEquals(
            1,
            sections.getAsJsonObject("result").get("sent").getAsInt(),
            sections.toString()
        );
        assertTrue(new String((byte[]) client.next(), StandardCharsets.UTF_8).contains(
            "minecraft:stone"
        ));
        JsonObject list = client.call("{\"id\":5,\"op\":\"worktree_list\",\"params\":{}}");
        assertEquals(
            JsonParser.parseString(
                "[{\"name\":\"wall\",\"checkpoints\":1,\"cells\":1,\"box\":[0,70,0,0,70,0],"
                    + "\"merged_at\":null}]"
            ),
            list.getAsJsonObject("result").get("items"),
            list.toString()
        );
        assertError(
            client.call("{\"id\":6,\"op\":\"worktree_remove\",\"params\":{\"name\":\"wall\"}}"),
            6,
            "worktree_unmerged"
        );
        JsonObject removed = client.call(
            "{\"id\":7,\"op\":\"worktree_remove\",\"params\":{\"name\":\"wall\",\"force\":true}}"
        );
        assertEquals(JsonParser.parseString("{}"), removed.get("result"), removed.toString());
        assertError(
            client.call("{\"id\":8,\"op\":\"log\",\"params\":{\"branch\":\"wall\"}}"),
            8,
            "worktree_not_found"
        );
    }

    @Test
    void aMergeWithConflictsAnswersWithThemInTheErrorObject() throws Exception {
        hello();
        client.send("{\"id\":2,\"op\":\"worktree_create\",\"params\":{\"name\":\"wall\"}}");
        client
            .send(
                "{\"id\":3,\"op\":\"commit\",\"params\":{\"branch\":\"wall\",\"request_id\":\""
                    + UUID.randomUUID()
                    + "\",\"kind\":\"run\",\"label\":\"a.py\",\"origin\":[0,0,0],\"states\":[\"minecraft:stone\"],"
                    + "\"cells\":[[0,70,0,0]],\"reads\":[]}}"
            );
        client
            .send(
                "{\"id\":4,\"op\":\"fake_set\",\"params\":{\"at\":[0,70,0],\"state\":\"minecraft:dirt\"}}"
            );
        for (int i = 0; i < 3; i++)
            assertTrue(client.reply().get("ok").getAsBoolean());
        JsonObject merge = client.call(
            "{\"id\":5,\"op\":\"worktree_merge\",\"params\":{\"name\":\"wall\",\"request_id\":\""
                + UUID.randomUUID()
                + "\"}}"
        );
        JsonObject error = merge.getAsJsonObject("error");
        assertEquals("conflicts", error.get("code").getAsString(), merge.toString());
        assertEquals(1, error.get("total").getAsInt());
        assertEquals(JsonParser.parseString("[0,70,0,0,70,0]"), error.get("box"));
        assertEquals(
            JsonParser
                .parseString(
                    "[{\"at\":[0,70,0],\"a\":\"minecraft:stone\",\"b\":\"minecraft:dirt\",\"base\":\"minecraft:air\"}]"
                ),
            error.get("items")
        );
        JsonObject conflicts = client.call(
            "{\"id\":6,\"op\":\"worktree_conflicts\",\"params\":{\"a\":\"wall\",\"b\":\"main\"}}"
        );
        assertEquals(
            error.get("items"),
            conflicts.getAsJsonObject("result").get("items"),
            conflicts.toString()
        );
        assertEquals("minecraft:dirt", backend.world.stateAt(0, 70, 0));
    }

    private static JsonObject result(JsonObject reply) {
        assertTrue(reply.get("ok").getAsBoolean(), reply.toString());
        return reply.getAsJsonObject("result");
    }

    private static JsonElement json(String text) {
        return JsonParser.parseString(text);
    }

    @Test
    void regionsAndAnnotationsListWithItemsAndTotalAndReportMissingNames() throws Exception {
        hello();
        assertEquals(
            json(
                "{\"region\":{\"name\":\"tower\",\"box\":[0,64,0,9,90,9],\"tags\":[\"from_agent\"],\"color\":\"yellow\","
                    + "\"description\":\"north\"}}"
            ),
            result(
                client
                    .call(
                        "{\"id\":2,\"op\":\"region_put\",\"params\":{\"name\":\"tower\",\"box\":[9,90,9,0,64,0],"
                            + "\"description\":\"north\"}}"
                    )
            )
        );
        result(
            client
                .call(
                    "{\"id\":3,\"op\":\"region_put\",\"params\":{\"name\":\"gate\",\"box\":[1,64,1,2,66,2]}}"
                )
        );
        assertEquals(
            json(
                "{\"items\":[{\"name\":\"tower\",\"box\":[0,64,0,9,90,9],\"tags\":[\"from_agent\"],\"color\":\"yellow\","
                    + "\"description\":\"north\"}],\"total\":2}"
            ),
            result(client.call(
                "{\"id\":4,\"op\":\"region_list\",\"params\":{\"page\":2,\"limit\":1}}"
            ))
        );
        assertError(
            client
                .call(
                    "{\"id\":5,\"op\":\"region_put\",\"params\":{\"name\":\"Tower\",\"box\":[0,64,0,1,64,1]}}"
                ),
            5,
            "invalid_region_name"
        );
        assertError(
            client
                .call(
                    "{\"id\":6,\"op\":\"region_put\",\"params\":{\"name\":\"sky\",\"box\":[0,300,0,1,320,1]}}"
                ),
            6,
            "outside_world"
        );
        assertEquals(
            json("{\"removed\":[\"gate\"]}"),
            result(client.call(
                "{\"id\":7,\"op\":\"region_remove\",\"params\":{\"names\":[\"gate\"]}}"
            ))
        );
        assertError(
            client.call("{\"id\":8,\"op\":\"region_remove\",\"params\":{\"names\":[\"gate\"]}}"),
            8,
            "region_not_found"
        );

        JsonObject put = result(
            client
                .call(
                    "{\"id\":9,\"op\":\"annotation_put\",\"params\":{\"id\":\"door\",\"kind\":\"label\","
                        + "\"at\":[0.5,65,0.5],\"text\":\"Door here\",\"color\":\"lime\",\"ttl_seconds\":60}}"
                )
        )
        .getAsJsonObject("annotation");
        assertEquals("lime", put.get("color").getAsString());
        assertTrue(
            put.get("expires").getAsString().matches("\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z"),
            put.toString()
        );
        JsonObject listed = result(client.call("{\"id\":10,\"op\":\"annotation_list\"}"));
        assertEquals(1, listed.get("total").getAsInt());
        assertEquals(put, listed.getAsJsonArray("items").get(0));
        assertError(
            client
                .call(
                    "{\"id\":11,\"op\":\"annotation_put\",\"params\":{\"id\":\"x\",\"kind\":\"label\",\"at\":[0,65,0]}}"
                ),
            11,
            "invalid_annotation"
        );
        assertEquals(
            json("{}"),
            result(client.call(
                "{\"id\":12,\"op\":\"annotation_remove\",\"params\":{\"id\":\"door\"}}"
            ))
        );
        assertError(
            client.call("{\"id\":13,\"op\":\"annotation_remove\",\"params\":{\"id\":\"door\"}}"),
            13,
            "annotation_not_found"
        );
    }

    @Test
    void playersShowEyesAndFeetAndTellReportsWhoGotTheLineAndBlockedTargets() throws Exception {
        hello();
        assertEquals(
            json("{\"items\":[],\"total\":0}"),
            result(client.call("{\"id\":2,\"op\":\"players\"}"))
        );
        assertError(
            client.call("{\"id\":3,\"op\":\"tell\",\"params\":{\"text\":\"hi\"}}"),
            3,
            "no_players"
        );
        result(
            client
                .call(
                    "{\"id\":4,\"op\":\"fake_player\",\"params\":{\"name\":\"Steve\",\"eye\":[0.5,65.62,0.5],\"yaw\":90}}"
                )
        );
        result(client.call(
            "{\"id\":5,\"op\":\"fake_player\",\"params\":{\"name\":\"alex\",\"eye\":[3,70,3]}}"
        ));
        assertEquals(
            json(
                """
                {"items":[{"name":"alex","eye":[3,70,3],"yaw":0,"pitch":0,"feet":[3,68.38,3]},
                          {"name":"Steve","eye":[0.5,65.62,0.5],"yaw":90,"pitch":0,"feet":[0.5,64,0.5]}],"total":2}"""
            ),
            result(client.call("{\"id\":6,\"op\":\"players\"}"))
        );

        assertEquals(
            json("{\"delivered\":[\"Steve\"]}"),
            result(
                client
                    .call(
                        "{\"id\":7,\"op\":\"tell\",\"params\":{\"text\":\"Look here\",\"player\":\"steve\",\"teleport\":{\"eye\":[5.5,65.62,5.5]}}}"
                    )
            )
        );
        assertError(
            client.call(
                "{\"id\":8,\"op\":\"tell\",\"params\":{\"text\":\"hi\",\"player\":\"Herobrine\"}}"
            ),
            8,
            "player_not_found"
        );
        assertError(
            client.call(
                "{\"id\":9,\"op\":\"tell\",\"params\":{\"text\":\"" + "x".repeat(46) + "\"}}"
            ),
            9,
            "invalid_params"
        );
        // Stone where the head would be: the eyes at 65.62 put the feet at 64 and the head at 65.
        client
            .send(
                "{\"id\":10,\"op\":\"fake_set\",\"params\":{\"at\":[5,65,5],\"state\":\"minecraft:stone\"}}"
            );
        result(client.reply());
        assertEquals(
            json("{\"delivered\":[\"alex\",\"Steve\"],\"blocked\":true,\"standing\":67.62}"),
            result(
                client
                    .call(
                        "{\"id\":11,\"op\":\"tell\",\"params\":{\"text\":\"Look here\",\"teleport\":{\"eye\":[5.5,65.62,5.5]}}}"
                    )
            )
        );
        assertEquals(
            List.of(true, false),
            backend.players.told().stream().map(FakePlayers.Line::button).toList()
        );
    }

    /** Sends {@code op} with {@code params} and returns its result. */
    private JsonObject done(String op, String params) throws InterruptedException {
        return result(client.call("{\"id\":50,\"op\":\"" + op + "\",\"params\":" + params + "}"));
    }

    private void refused(String code, String op, String params) throws InterruptedException {
        assertError(
            client.call("{\"id\":51,\"op\":\"" + op + "\",\"params\":" + params + "}"),
            51,
            code
        );
    }

    /** The names {@code region_list} gives. */
    private List<String> regions(String params) throws InterruptedException {
        return done("region_list", params)
            .getAsJsonArray("items")
            .asList()
            .stream()
            .map(each -> each.getAsJsonObject().get("name").getAsString())
            .toList();
    }

    private void commit(String branch, String cells) throws InterruptedException {
        done(
            "commit",
            "{\"branch\":\""
                + branch
                + "\",\"request_id\":\""
                + UUID.randomUUID()
                + "\",\"kind\":\"run\",\"label\":\"a.py\","
                + "\"origin\":[0,64,0],\"states\":[\"minecraft:stone\"],\"cells\":"
                + cells
                + ",\"reads\":[]}"
        );
    }

    @Test
    void theLastChangeFollowsTheHistoryOfEachBranchAndCanOnlyBeShownAndHidden() throws Exception {
        hello();
        assertEquals(List.of(), regions("{}"));
        commit("main", "[[0,64,0,0],[4,70,2,0]]");
        done("worktree_create", "{\"name\":\"wall\"}");
        commit("wall", "[[9,64,9,0]]");
        assertEquals(
            json(
                """
                {"items":[{"name":"last_change","box":[0,64,0,4,70,2],"tags":["from_run"],"color":"light_blue","description":"","branch":"main"},
                          {"name":"last_change.wall","box":[9,64,9,9,64,9],"tags":["from_run"],"color":"light_blue","description":"","branch":"wall"}],
                 "total":2}"""
            ),
            done("region_list", "{\"tags\":[\"from_run\"]}")
        );

        done("region_put", "{\"name\":\"tower\",\"box\":[0,64,0,1,65,1]}");
        refused(
            "invalid_region_name",
            "region_put",
            "{\"name\":\"last_change.x\",\"box\":[0,64,0,1,65,1]}"
        );
        refused("region_reserved", "region_remove", "{\"names\":[\"tower\",\"last_change\"]}");
        assertEquals(json("{\"removed\":[\"tower\"]}"), done("region_remove", "{\"all\":true}"));
        assertEquals(List.of("last_change", "last_change.wall"), regions("{}"));

        done("undo", "{\"branch\":\"main\",\"count\":1}");
        done("worktree_remove", "{\"name\":\"wall\",\"force\":true}");
        assertEquals(List.of(), regions("{}"));
    }

    @Test
    void aScriptsRegionsReplaceItsEarlierOnesOnThatBranchAndNobodyElses() throws Exception {
        hello();
        done("worktree_create", "{\"name\":\"wall\"}");
        done("region_put", "{\"name\":\"mine\",\"box\":[0,64,0,1,65,1]}");
        String box = "\"box\":[0,64,0,1,65,1]}";
        assertEquals(
            json("{\"saved\":[\"house\",\"attic\"],\"removed\":[]}"),
            done(
                "region_save_script",
                "{\"script\":\"My House.py\",\"branch\":\"main\",\"regions\":[{\"name\":\"house\",\"tags\":[\"hall\"],"
                    + box
                    + ",{\"name\":\"attic\","
                    + box
                    + "]}"
            )
        );
        assertEquals(
            json(
                "[{\"name\":\"house\",\"box\":[0,64,0,1,65,1],\"tags\":[\"hall\",\"from_script\",\"script_my_house\"],\"color\":\"red\","
                    + "\"description\":\"\",\"script\":\"My House.py\",\"branch\":\"main\"}]"
            ),
            done("region_list", "{\"tags\":[\"hall\"]}").get("items")
        );
        done(
            "region_save_script",
            "{\"script\":\"other.py\",\"branch\":\"main\",\"regions\":[{\"name\":\"theirs\","
                + box
                + "]}"
        );

        // A taken name changes nothing, not even the regions the run would have replaced.
        for (String taken : List.of("mine", "theirs")) {
            refused(
                "region_name_taken",
                "region_save_script",
                "{\"script\":\"My House.py\",\"branch\":\"main\",\"regions\":[{\"name\":\""
                    + taken
                    + "\","
                    + box
                    + "]}"
            );
        }
        refused(
            "invalid_region",
            "region_save_script",
            "{\"script\":\"My House.py\",\"branch\":\"main\",\"regions\":[{\"name\":\"a\","
                + box
                + ",{\"name\":\"a\","
                + box
                + "]}"
        );
        assertEquals(List.of("attic", "house", "mine", "theirs"), regions("{}"));

        // On a worktree the script saves its own region of the name and leaves the one of main.
        assertEquals(
            json("{\"saved\":[\"house+wall\"],\"removed\":[]}"),
            done(
                "region_save_script",
                "{\"script\":\"My House.py\",\"branch\":\"wall\",\"regions\":[{\"name\":\"house\","
                    + box
                    + "]}"
            )
        );
        assertEquals(List.of("attic", "house", "house+wall", "mine", "theirs"), regions("{}"));
        assertEquals(
            json("{\"saved\":[\"house\"],\"removed\":[\"attic\"]}"),
            done(
                "region_save_script",
                "{\"script\":\"My House.py\",\"branch\":\"main\",\"regions\":[{\"name\":\"house\","
                    + box
                    + "]}"
            )
        );
        assertEquals(List.of("house", "house+wall", "mine", "theirs"), regions("{}"));
        done("worktree_remove", "{\"name\":\"wall\"}");
        assertEquals(List.of("house", "mine", "theirs"), regions("{}"));
    }

    @Test
    void puttingAndTaggingARegionKeepWhatIsNotGiven() throws Exception {
        hello();
        done(
            "region_put",
            "{\"name\":\"gate\",\"box\":[0,64,0,1,65,1],\"tags\":[\"tower_base\",\"north\"],\"color\":\"black\",\"description\":\"d\",\"ttl_seconds\":60}"
        );
        JsonObject again = done("region_put", "{\"name\":\"gate\",\"box\":[5,64,5,6,65,6]}")
            .getAsJsonObject("region");
        assertEquals(
            json(
                "{\"name\":\"gate\",\"box\":[5,64,5,6,65,6],\"tags\":[\"tower_base\",\"north\",\"from_agent\"],\"color\":\"black\",\"description\":\"d\"}"
            ),
            again
        );
        JsonObject tagged = done(
            "region_tag",
            "{\"name\":\"gate\",\"add\":[\"north\",\"west\"],\"remove\":[\"tower_base\",\"gone\"]}"
        )
        .getAsJsonObject("region");
        assertEquals(json("[\"north\",\"west\",\"from_agent\"]"), tagged.get("tags"));
        for (String bad : List.of(
            "\"tags\":[\"from_player\"]",
            "\"tags\":[\"script_x\"]",
            "\"tags\":[\"a\",\"a\"]",
            "\"tags\":[\"#a\"]",
            "\"tags\":\"a\"",
            "\"color\":\"teal\"",
            "\"description\":\"a\\nb\"",
            "\"ttl_seconds\":0",
            "\"ttl_seconds\":86401",
            "\"ttl_seconds\":1.5"
        )) {
            refused(
                "invalid_region",
                "region_put",
                "{\"name\":\"gate\",\"box\":[0,64,0,1,65,1]," + bad + "}"
            );
        }
        refused("invalid_region", "region_tag", "{\"name\":\"gate\",\"remove\":[\"from_agent\"]}");
    }

    @Test
    void showAndHideGiveEveryPlayerTheirRulesAndTakeExactlyOneKindOfTarget() throws Exception {
        hello();
        done("region_put", "{\"name\":\"gate\",\"box\":[0,64,0,1,65,1]}");
        assertEquals(json("{\"players\":[]}"), done("region_hide", "{\"all\":true}"));
        done("fake_player", "{\"name\":\"Steve\",\"eye\":[0,70,0]}");
        done("fake_player", "{\"name\":\"alex\",\"eye\":[0,70,0]}");
        refused("region_not_found", "region_hide", "{\"names\":[\"gate\",\"nope\"]}");
        for (String bad : List.of(
            "{}",
            "{\"names\":[\"gate\"],\"all\":true}",
            "{\"names\":[]}",
            "{\"all\":false}"
        ))
            refused("invalid_params", "region_hide", bad);
        assertEquals("", backend.players.rules("alex").encode());
        assertEquals(
            json("{\"players\":[\"alex\",\"Steve\"]}"),
            done("region_hide", "{\"tags\":[\"none_has_it\",\"from_agent\"]}")
        );
        done("region_show", "{\"names\":[\"gate\"]}");
        assertEquals(
            "-tag:none_has_it -tag:from_agent +name:gate",
            backend.players.rules("Steve").encode()
        );
    }
}
