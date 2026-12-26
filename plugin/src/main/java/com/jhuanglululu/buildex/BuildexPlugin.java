package com.jhuanglululu.buildex;

import com.jhuanglululu.buildex.comm.Annotations;
import com.jhuanglululu.buildex.comm.Communication;
import com.jhuanglululu.buildex.comm.LastChanges;
import com.jhuanglululu.buildex.comm.PlayerRules;
import com.jhuanglululu.buildex.comm.RegionCommand;
import com.jhuanglululu.buildex.comm.Regions;
import com.jhuanglululu.buildex.history.DiskHistory;
import com.jhuanglululu.buildex.message.LifecycleMessages;
import com.jhuanglululu.buildex.paper.AnnotationDrawing;
import com.jhuanglululu.buildex.paper.PaperBackend;
import com.jhuanglululu.buildex.paper.PaperPlayers;
import com.jhuanglululu.buildex.paper.RegionDrawing;
import com.jhuanglululu.buildex.protocol.ProtocolServer;
import com.jhuanglululu.buildex.transport.BridgeAuth;
import com.jhuanglululu.buildex.transport.BridgeConfig;
import com.jhuanglululu.buildex.transport.BridgeSocket;
import com.jhuanglululu.buildex.transport.BridgeTls;
import com.jhuanglululu.buildex.view.ViewFeature;
import com.jhuanglululu.buildex.worktree.Worktrees;
import java.io.File;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.file.Path;
import java.security.GeneralSecurityException;
import java.time.Instant;
import java.util.function.BiConsumer;
import org.bukkit.plugin.java.JavaPlugin;

public final class BuildexPlugin extends JavaPlugin {
    /** The most checkpoints a branch may keep. */
    private static final int MAX_CHECKPOINTS = 100_000;
    private PaperBackend backend;
    private ProtocolServer server;
    private ViewFeature viewing;
    private Annotations annotations;
    private AnnotationDrawing drawing;
    private RegionDrawing regionDrawing;

    @Override
    public void onEnable() {
        saveDefaultConfig();
        // getInt falls back to the default for text, so check the type before the range.
        Object configured = getConfig().get("bridge.port");
        int port = configured instanceof Integer value ? value : 0;
        if (port < 1 || port > 65535) {
            LifecycleMessages.invalidPort(getComponentLogger(), configured);
            getServer().getPluginManager().disablePlugin(this);
            return;
        }
        Object configuredBind = getConfig().get("bridge.bind-address");
        InetAddress bind = BridgeConfig.bindAddress(configuredBind);
        if (bind == null) {
            LifecycleMessages.invalidBindAddress(getComponentLogger(), configuredBind);
            getServer().getPluginManager().disablePlugin(this);
            return;
        }
        Object configuredKeep = getConfig().get("history.checkpoints-per-branch");
        int keep = configuredKeep instanceof Integer value ? value : 0;
        if (keep < 1 || keep > MAX_CHECKPOINTS) {
            LifecycleMessages.invalidCheckpointCount(
                getComponentLogger(),
                configuredKeep,
                MAX_CHECKPOINTS
            );
            getServer().getPluginManager().disablePlugin(this);
            return;
        }
        BridgeSocket.Remote remote = null;
        if (BridgeConfig.remote(bind)) {
            // Never plain WebSocket off this computer: without TLS and a token the plugin stops here.
            remote = remoteAccess();
            if (remote == null) {
                getServer().getPluginManager().disablePlugin(this);
                return;
            }
        }
        boolean fawe = getServer().getPluginManager().isPluginEnabled("FastAsyncWorldEdit");
        PaperBackend worlds = new PaperBackend(
            this,
            fawe,
            (what, failure) -> LifecycleMessages.unexpected(getComponentLogger(), what, failure),
            failure -> LifecycleMessages.blockListUnavailable(getComponentLogger(), failure)
        );
        BiConsumer<String, Throwable> historyProblem = (problem, cause) -> LifecycleMessages
            .historyProblem(getComponentLogger(), problem, cause);
        DiskHistory history =
            new DiskHistory(getDataFolder().toPath().resolve("history"), keep, historyProblem);
        Worktrees worktrees =
            new Worktrees(getDataFolder().toPath().resolve("worktrees"), history, historyProblem);
        Regions regions = new Regions(
            getDataFolder().toPath().resolve("regions"),
            Instant::now,
            new LastChanges(history, worktrees)::of,
            historyProblem
        );
        PlayerRules rules = new PlayerRules(this);
        PaperPlayers players = new PaperPlayers(this, rules);
        Annotations marks = new Annotations(Instant::now);
        Communication communication = new Communication(regions, marks, players);
        ProtocolServer started = new ProtocolServer(
            worlds,
            new InetSocketAddress(bind, port),
            remote,
            history,
            worktrees,
            communication,
            Instant::now,
            new ProtocolServer.Log() {
                @Override
                public void refused(InetAddress peer, BridgeAuth.Verdict verdict) {
                    LifecycleMessages.refused(getComponentLogger(), peer, verdict);
                }
                @Override
                public void connectionError(Exception failure) {
                    LifecycleMessages.connectionError(getComponentLogger(), failure);
                }
                @Override
                public void unexpected(String what, Throwable failure) {
                    LifecycleMessages.unexpected(getComponentLogger(), what, failure);
                }
            }
        );
        try {
            started.start();
        } catch (IOException exception) {
            started.close();
            worlds.close();
            LifecycleMessages.startFailed(getComponentLogger(), port, exception);
            getServer().getPluginManager().disablePlugin(this);
            return;
        }
        // Assigned only after a successful start, so a failed start prints no "Stopped" line.
        backend = worlds;
        server = started;
        annotations = marks;
        drawing = new AnnotationDrawing(this, marks);
        BiConsumer<String, Throwable> unexpected =
            (what, failure) -> LifecycleMessages.unexpected(getComponentLogger(), what, failure);
        regionDrawing = new RegionDrawing(this, regions, rules, unexpected);
        RegionCommand.register(this, regions, rules, players::teleportInto, fawe, unexpected);
        if (remote == null)
            LifecycleMessages.ready(getComponentLogger(), port);
        else
            LifecycleMessages.readyRemote(getComponentLogger(), bind, port);
        if (!fawe)
            LifecycleMessages.commitsNeedFawe(getComponentLogger());
        boolean packetEvents = getServer().getPluginManager().isPluginEnabled("packetevents");
        viewing = ViewFeature.enable(
            this,
            worktrees,
            fawe,
            packetEvents,
            (what, failure) -> LifecycleMessages.unexpected(getComponentLogger(), what, failure)
        );
        if (!packetEvents)
            LifecycleMessages.viewingNeedsPacketEvents(getComponentLogger());
    }

    /** The token (generated into config.yml when blank) and the TLS files, or null after logging why not. */
    private BridgeSocket.Remote remoteAccess() {
        File configFile = new File(getDataFolder(), "config.yml");
        BridgeConfig.Token token;
        try {
            token = BridgeConfig.token(getConfig(), configFile);
        } catch (IllegalArgumentException unusable) {
            LifecycleMessages.invalidToken(getComponentLogger(), unusable.getMessage());
            return null;
        } catch (IOException failure) {
            LifecycleMessages.remoteNotStarted(getComponentLogger(), failure);
            return null;
        }
        if (token.generated())
            LifecycleMessages.tokenGenerated(getComponentLogger(), configFile.toPath());
        Path folder = getDataFolder().toPath().resolve("tls");
        BridgeTls.Material tls;
        try {
            tls = BridgeTls.loadOrCreate(folder);
        } catch (IOException | GeneralSecurityException failure) {
            LifecycleMessages.remoteNotStarted(getComponentLogger(), failure);
            return null;
        }
        if (tls.generated())
            LifecycleMessages.certificateGenerated(getComponentLogger(), folder);
        LifecycleMessages.certificateFingerprint(getComponentLogger(), tls.fingerprint());
        return new BridgeSocket.Remote(tls.context(), new BridgeAuth(token.value()));
    }

    @Override
    public void onDisable() {
        if (viewing != null) {
            viewing.close();
            viewing = null;
        }
        if (regionDrawing != null) {
            regionDrawing.close();
            regionDrawing = null;
        }
        if (drawing != null) {
            drawing.close();
            annotations.clear();
            drawing = null;
            annotations = null;
        }
        if (server != null) {
            server.close();
            backend.close();
            server = null;
            backend = null;
            LifecycleMessages.stopped(getComponentLogger());
        }
    }
}
