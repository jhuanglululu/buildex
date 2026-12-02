package com.jhuanglululu.buildex.world;

import java.util.List;

/**
 * What a capture reads of some sections in one pass: the sections, in the order asked for, and
 * the entities of their chunks whose origin is inside the capture's box.
 */
public record Captured(List<SectionContent> sections, List<CapturedEntity> entities) {}
