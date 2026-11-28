// The renderer's shaders, compiled at run time with `makeLibrary(source:)`, so a compile error
// reaches the caller with the compiler's message.
//
// Colour: with the function constant `encodedMaths` (the app's look) the encoded texture values
// are multiplied by the vertex colours and blended as they are, as the game does; without it
// textures are decoded from sRGB to linear, multiplied and blended in linear and the result
// encoded to sRGB, as the old SceneKit renderer did. The other look switches (`RenderContext.LookOptions`) are function
// constants too: mipmaps, translucent faces at full size, premultiplied texels.
enum MetalShaders {
  static let source = """
    #include <metal_stdlib>
    using namespace metal;

    constant bool encodedMaths [[function_constant(0)]];
    // The translucent passes sample a texture's full-size level only, as SceneKit's translucent
    // faces did (their material had no mip filter).
    constant bool translucentPass [[function_constant(1)]];
    // Opaque and cutout faces sample mip levels; off, the full-size level only.
    constant bool mipmaps [[function_constant(2)]];
    // Translucent faces that do not move, scroll or glint sample the full-size level only.
    constant bool translucentFullSize [[function_constant(3)]];
    // Texels are stored premultiplied by alpha; each sample is divided by its alpha.
    constant bool premultipliedTexels [[function_constant(4)]];

    struct TerrainVertex {
      ushort x, y, z, texture;
      ushort u, v;
      uchar4 color;
      uchar sky, block;
      ushort flags;
    };

    struct Frame {
      float4x4 viewProjection;
      int4 cameraCell;
      float4 cameraFraction;
    };

    struct TextureInfo {
      uint array;
      uint layer;
      uint animation;
      uint unused;
    };

    struct AnimationState {
      uint layerA;
      uint layerB;
      float blend;
      uint unused;
    };

    // Every texture array, by slot, in an argument buffer: as many sizes as there are slots.
    struct TextureSet {
      array<texture2d_array<float>, 1024> arrays [[id(0)]];
    };

    struct Varyings {
      float4 position [[position]];
      float2 uv;
      float4 color;
      uint texture [[flat]];
    };

    // The lightmap at a smooth-light sample (sky, block; above 15 sky is full bright), blended
    // between the four nearest of its 16 × 16 entries.
    float3 lightAt(float2 sample, constant float4 *palette) {
      if (sample.x > 15) { return float3(1); }
      float s = clamp(sample.x, 0.0, 15.0);
      float b = clamp(sample.y, 0.0, 15.0);
      int s0 = int(s);
      int b0 = int(b);
      int s1 = min(15, s0 + 1);
      int b1 = min(15, b0 + 1);
      float sx = s - float(s0);
      float bx = b - float(b0);
      float3 low = palette[s0 * 16 + b0].rgb * (1 - sx) + palette[s1 * 16 + b0].rgb * sx;
      float3 high = palette[s0 * 16 + b1].rgb * (1 - sx) + palette[s1 * 16 + b1].rgb * sx;
      return low * (1 - bx) + high * bx;
    }

    vertex Varyings terrainVertex(
      uint id [[vertex_id]], device const TerrainVertex *vertices [[buffer(0)]],
      constant Frame &frame [[buffer(1)]], constant int4 &origin [[buffer(2)]],
      constant float4 *lightmap [[buffer(3)]]
    ) {
      TerrainVertex v = vertices[id];
      float3 local = float3(v.x, v.y, v.z) / 2048.0 - 8.0;
      float3 offset = float3(origin.xyz - frame.cameraCell.xyz);
      float3 position = offset + local - frame.cameraFraction.xyz;
      Varyings out;
      out.position = frame.viewProjection * float4(position, 1);
      out.uv = float2(v.u, v.v) / 65535.0;
      float4 base = float4(v.color) / 255.0;
      float2 light = v.sky == 255 ? float2(16, 16) : float2(v.sky, v.block) / 16.0;
      out.color = float4(base.rgb * lightAt(light, lightmap), base.a);
      out.texture = v.texture;
      return out;
    }

    float3 linearFromEncoded(float3 c) {
      return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045);
    }

    float4 texel(
      uint id, float2 uv, constant TextureInfo *infos, constant AnimationState *animations,
      constant TextureSet &set, bool baseLevel
    ) {
      // Anisotropic level choice, as SceneKit's materials sample: at a grazing angle the level
      // follows the texture's shorter extent on screen, not its longer.
      constexpr sampler nearest(
        filter::nearest, mip_filter::nearest, address::repeat, max_anisotropy(16));
      // The translucent passes' full-size level, still chosen anisotropically: SceneKit's
      // translucent atlas had no mip levels but kept its materials' anisotropy.
      constexpr sampler fullSize(
        filter::nearest, mip_filter::nearest, address::repeat, max_anisotropy(16),
        lod_clamp(0.0, 0.0));
      TextureInfo info = infos[id];
      uint layerA = info.layer;
      uint layerB = info.layer;
      float blend = 0;
      if (info.animation != 0xffffffff) {
        AnimationState state = animations[info.animation];
        layerA = info.layer + state.layerA;
        layerB = info.layer + state.layerB;
        blend = state.blend;
      }
      texture2d_array<float> array = set.arrays[min(info.array, 1023u)];
      bool full = baseLevel || !mipmaps;
      float4 a = full ? array.sample(fullSize, uv, layerA) : array.sample(nearest, uv, layerA);
      if (premultipliedTexels) { a = a.a > 0 ? float4(a.rgb / a.a, a.a) : float4(0); }
      if (blend > 0) {
        // Blended as the old renderer blended its frames: in encoded values, premultiplied.
        float4 b = full ? array.sample(fullSize, uv, layerB) : array.sample(nearest, uv, layerB);
        if (premultipliedTexels) { b = b.a > 0 ? float4(b.rgb / b.a, b.a) : float4(0); }
        float4 pa = float4(a.rgb * a.a, a.a);
        float4 pb = float4(b.rgb * b.a, b.a);
        float4 p = round((pa * (1 - blend) + pb * blend) * 255) / 255;
        a = p.a > 0 ? float4(p.rgb / p.a, p.a) : float4(0);
      }
      return a;
    }

    fragment float4 terrainFragment(
      Varyings in [[stage_in]], constant TextureInfo *infos [[buffer(0)]],
      constant AnimationState *animations [[buffer(1)]],
      constant TextureSet &set [[buffer(4)]]
    ) {
      float4 t = texel(
        in.texture, in.uv, infos, animations, set, translucentPass && translucentFullSize);
      float alpha = t.a * in.color.a;
      if (alpha < 0.1) { discard_fragment(); }
      float3 rgb = encodedMaths ? t.rgb * in.color.rgb : linearFromEncoded(t.rgb) * in.color.rgb;
      return float4(rgb, alpha);
    }

    // MARK: Detail

    struct DetailVertex {
      packed_float3 position;
      packed_float2 uv;
      ushort texture;
      uchar sky, block;
      uchar4 color;
      ushort part;
      ushort flags;
    };

    // A part's pose this picture: its transform in the mesh's coordinates and its UV offset.
    struct PartState {
      float4x4 transform;
      float4 uvOffset;
    };

    struct DetailVaryings {
      float4 position [[position]];
      float2 uv;
      float4 color;
      uint texture [[flat]];
      uint flags [[flat]];
      uint part [[flat]];
    };

    struct DetailUniforms {
      float glintTime;
      float unused0, unused1, unused2;
    };

    vertex DetailVaryings detailVertex(
      uint id [[vertex_id]], device const DetailVertex *vertices [[buffer(0)]],
      constant Frame &frame [[buffer(1)]], constant int4 &origin [[buffer(2)]],
      constant float4 *lightmap [[buffer(3)]], device const PartState *parts [[buffer(4)]]
    ) {
      DetailVertex v = vertices[id];
      float3 local = float3(v.position);
      float2 uv = float2(v.uv);
      if (v.part > 0) {
        PartState state = parts[v.part - 1];
        local = (state.transform * float4(local, 1)).xyz;
        uv += state.uvOffset.xy;
      }
      float3 offset = float3(origin.xyz - frame.cameraCell.xyz);
      float3 position = offset + local - frame.cameraFraction.xyz;
      DetailVaryings out;
      out.position = frame.viewProjection * float4(position, 1);
      out.uv = uv;
      float4 base = float4(v.color) / 255.0;
      float2 light = v.sky == 255 ? float2(16, 16) : float2(v.sky, v.block) / 16.0;
      out.color = float4(base.rgb * lightAt(light, lightmap), base.a);
      out.texture = v.texture;
      out.flags = v.flags;
      out.part = v.part;
      return out;
    }

    // The enchantment glint as the old renderer's material added it: the foil scrolled,
    // turned 10° and scaled, squared and added at 0.5625 in linear light.
    fragment float4 detailFragment(
      DetailVaryings in [[stage_in]], constant TextureInfo *infos [[buffer(0)]],
      constant AnimationState *animations [[buffer(1)]],
      constant DetailUniforms &uniforms [[buffer(2)]],
      constant TextureSet &set [[buffer(4)]],
      texture2d<float> itemGlint [[texture(32)]], texture2d<float> armorGlint [[texture(33)]]
    ) {
      // The old SceneKit renderer packed still translucent faces without glint into its
      // unmipmapped atlas; moving, scrolling and glinting ones kept their own mipmapped materials.
      bool baseLevel =
        translucentPass && translucentFullSize && in.part == 0 && (in.flags & 4) == 0;
      float4 t = texel(in.texture, in.uv, infos, animations, set, baseLevel);
      float alpha = t.a * in.color.a;
      if (alpha < 0.1) { discard_fragment(); }
      float3 rgb = encodedMaths ? t.rgb * in.color.rgb : linearFromEncoded(t.rgb) * in.color.rgb;
      if ((in.flags & 4) != 0) {
        bool armor = (in.flags & 8) != 0;
        float scale = armor ? 0.16 : (in.flags & 16) != 0 ? 0.5 : 8.0;
        float ticks = uniforms.glintTime * 4000.0;
        float2 offset = float2(-fmod(ticks, 110000.0) / 110000.0, fmod(ticks, 30000.0) / 30000.0);
        float2 p = in.uv * scale;
        float2 uv = float2(0.984807753 * p.x - 0.173648178 * p.y,
                           0.173648178 * p.x + 0.984807753 * p.y) + offset;
        constexpr sampler glintSampler(coord::normalized, address::repeat, filter::linear);
        float4 foil = armor ? armorGlint.sample(glintSampler, uv) : itemGlint.sample(glintSampler, uv);
        if (foil.a >= 0.1) { rgb += foil.rgb * foil.rgb * 0.5625; }
      }
      return float4(rgb, alpha);
    }

    // MARK: End portal

    struct PortalVaryings {
      float4 position [[position]];
      float4 projection;
      uint texture [[flat]];
      uint layers [[flat]];
    };

    vertex PortalVaryings portalVertex(
      uint id [[vertex_id]], device const TerrainVertex *vertices [[buffer(0)]],
      constant Frame &frame [[buffer(1)]], constant int4 &origin [[buffer(2)]]
    ) {
      TerrainVertex v = vertices[id];
      float3 local = float3(v.x, v.y, v.z) / 2048.0 - 8.0;
      float3 offset = float3(origin.xyz - frame.cameraCell.xyz);
      float3 position = offset + local - frame.cameraFraction.xyz;
      PortalVaryings out;
      float4 clip = frame.viewProjection * float4(position, 1);
      out.position = clip;
      out.projection = float4((clip.xy + clip.ww) * 0.5, clip.zw);
      out.texture = v.texture;
      out.layers = (v.flags >> 2) & 31;
      return out;
    }

    // The end portal and gateway as the old renderer's material drew them: the End sky seen
    // through the screen, and up to 16 layers of the portal's stars turned and scrolled.
    fragment float4 portalFragment(
      PortalVaryings in [[stage_in]], constant TextureInfo *infos [[buffer(0)]],
      constant float &time [[buffer(2)]],
      constant TextureSet &set [[buffer(4)]],
      texture2d<float> endSky [[texture(32)]]
    ) {
      constexpr sampler portalSampler(
        coord::normalized, address::repeat, filter::nearest, mip_filter::none);
      const float3 colors[16] = {
        float3(0.022087, 0.098399, 0.110818), float3(0.011892, 0.095924, 0.089485),
        float3(0.027636, 0.101689, 0.100326), float3(0.046564, 0.109883, 0.114838),
        float3(0.064901, 0.117696, 0.097189), float3(0.063761, 0.086895, 0.123646),
        float3(0.084817, 0.111994, 0.166380), float3(0.097489, 0.154120, 0.091064),
        float3(0.106152, 0.131144, 0.195191), float3(0.097721, 0.110188, 0.187229),
        float3(0.133516, 0.138278, 0.148582), float3(0.070006, 0.243332, 0.235792),
        float3(0.196766, 0.142899, 0.214696), float3(0.047281, 0.315338, 0.321970),
        float3(0.204675, 0.390010, 0.302066), float3(0.080955, 0.314821, 0.661491)
      };
      TextureInfo info = infos[in.texture];
      float2 projected = in.projection.xy / max(0.00001, in.projection.w);
      float3 color = endSky.sample(portalSampler, projected).rgb * colors[0];
      float gameTime = time / 1200.0;
      int layers = clamp(int(in.layers), 1, 16);
      for (int i = 0; i < layers; ++i) {
        float layer = float(i + 1);
        float angle = fmod((layer * layer * 4321.0 + layer * 9.0) * 2.0, 360.0) * 0.0174532925199433;
        float2 p = projected * ((4.5 - layer / 4.0) * 2.0);
        float2 rotated = float2(cos(angle) * p.x - sin(angle) * p.y,
                                sin(angle) * p.x + cos(angle) * p.y);
        float2 shift = float2(17.0 / layer, (2.0 + layer / 1.5) * gameTime * 1.5);
        float2 uv = (rotated + shift) * 0.5 + 0.25;
        float4 texel = set.arrays[min(info.array, 1023u)]
          .sample(portalSampler, uv, info.layer, level(0));
        // As every other sample: straight colour back from premultiplied texels (the portal
        // texture is opaque today, so this changes nothing unless a pack gives it alpha).
        if (premultipliedTexels) {
          texel = texel.a > 0 ? float4(texel.rgb / texel.a, texel.a) : float4(0);
        }
        float3 stars = texel.rgb;
        color += (encodedMaths ? stars : linearFromEncoded(stars)) * colors[i];
      }
      return float4(color, 1.0);
    }

    // MARK: Sky

    struct SkyUniforms {
      float4x4 inverseViewProjection;
      float4 sunDirection;
      float4 top;
      float4 horizon;
      float daylight;
      float rain;
      uint dimension;
      uint unused;
    };

    struct SkyVaryings {
      float4 position [[position]];
      float2 ndc;
    };

    vertex SkyVaryings skyVertex(uint id [[vertex_id]]) {
      float2 corner = float2((id << 1) & 2, id & 2);
      SkyVaryings out;
      out.ndc = corner * 2 - 1;
      out.position = float4(out.ndc, 0, 1);
      return out;
    }

    // A texel as SnapshotSky's Pixels samples one: nearest, premultiplied bytes.
    float4 pixel(texture2d<float> image, float u, float v) {
      uint w = image.get_width();
      uint h = image.get_height();
      uint x = min(w - 1, uint(max(0.0, u * float(w))));
      uint y = min(h - 1, uint(max(0.0, v * float(h))));
      return image.read(uint2(x, y));
    }

    float3 celestial(float3 direction, float3 center, texture2d<float> image, float size, float rain) {
      float depth = dot(direction, center);
      if (depth <= 0) { return float3(0); }
      float3 right = float3(0, 0, 1);
      float3 up = cross(center, right);
      float u = dot(direction, right) / depth / size / 2 + 0.5;
      float v = 0.5 - dot(direction, up) / depth / size / 2;
      if (u < 0 || u >= 1 || v < 0 || v >= 1) { return float3(0); }
      float4 p = pixel(image, u, v);
      return p.rgb * p.a * (1 - rain);
    }

    fragment float4 skyFragment(
      SkyVaryings in [[stage_in]], constant SkyUniforms &sky [[buffer(0)]],
      texture2d<float> sun [[texture(0)]], texture2d<float> moon [[texture(1)]],
      texture2d<float> endSky [[texture(2)]]
    ) {
      float4 far = sky.inverseViewProjection * float4(in.ndc, 0.5, 1);
      float3 direction = normalize(far.xyz / far.w);
      float3 color;
      if (sky.dimension == 1) {
        color = float3(0.2, 0.03, 0.03);
      } else if (sky.dimension == 2) {
        // The face pixel of SnapshotSky's cube the direction falls on.
        float3 a = abs(direction);
        float3 forward, right, down;
        if (a.x >= a.y && a.x >= a.z) {
          forward = float3(sign(direction.x), 0, 0);
          right = direction.x > 0 ? float3(0, 0, -1) : float3(0, 0, 1);
          down = float3(0, -1, 0);
        } else if (a.y >= a.z) {
          forward = float3(0, sign(direction.y), 0);
          right = float3(1, 0, 0);
          down = direction.y > 0 ? float3(0, 0, 1) : float3(0, 0, -1);
        } else {
          forward = float3(0, 0, sign(direction.z));
          right = direction.z > 0 ? float3(1, 0, 0) : float3(-1, 0, 0);
          down = float3(0, -1, 0);
        }
        float3 d = direction / dot(direction, forward);
        float x = floor((dot(d, right) + 1) * 256);
        float y = floor((dot(d, down) + 1) * 256);
        float4 p = pixel(endSky, fmod(x, 64.0) / 64, fmod(y, 64.0) / 64);
        color = p.rgb * 0.16;
      } else {
        float mixAmount = pow(max(0.0, direction.y), 0.35);
        color = sky.horizon.rgb * (1 - mixAmount) + sky.top.rgb * mixAmount;
        // Below the horizon the horizon's colour, not a darkening void.
        float3 s = sky.sunDirection.xyz;
        float sunset = max(0.0, 1 - abs(s.y) * 4)
          * pow(max(0.0, dot(direction, float3(s.x, 0, 0))), 4.0)
          * max(0.0, 1 - abs(direction.y) * 3) * (1 - sky.rain);
        color = color * (1 - sunset * 0.7) + float3(1, 0.32, 0.06) * sunset * 0.7;
        if (direction.y > 0) {
          color += celestial(direction, s, sun, 0.3, sky.rain);
          color += celestial(direction, -s, moon, 0.2, sky.rain);
        }
        float longitude = atan2(direction.z, direction.x);
        float latitude = asin(direction.y);
        int sx = int(floor((longitude + M_PI_F) * 220));
        int sy = int(floor((latitude + M_PI_F / 2) * 220));
        uint hash = (uint(sx) * 73856093u) ^ (uint(sy) * 19349663u);
        if (direction.y > 0 && hash % 211 == 0) {
          color += float3(pow(1 - sky.daylight, 4.0) * (1 - sky.rain) * 0.25);
        }
      }
      // Stored in bytes, as the cube faces were.
      color = floor(clamp(color, 0.0, 1.0) * 255) / 255;
      return float4(encodedMaths ? color : linearFromEncoded(color), 1);
    }

    // MARK: Overlays

    // A mark drawn with the blocks (an annotation's line, box or label, a region's outline or
    // name, the ground grid): its position from the marks' origin block, how far along the
    // camera's right and up it is moved (a label's corner, so labels face the camera), where in
    // the label image it is (u below 0 for none), its colour in encoded bytes and its coverage,
    // drawn flat.
    struct OverlayVertex {
      packed_float3 position;
      packed_float2 shift;
      packed_float2 uv;
      uchar4 color;
    };

    struct OverlayFrame {
      int4 origin;
      float4 right;
      float4 up;
    };

    struct OverlayVaryings {
      float4 position [[position]];
      float2 uv;
      float4 color;
    };

    vertex OverlayVaryings overlayVertex(
      uint id [[vertex_id]], device const OverlayVertex *vertices [[buffer(0)]],
      constant Frame &frame [[buffer(1)]], constant OverlayFrame &marks [[buffer(2)]]
    ) {
      OverlayVertex v = vertices[id];
      float2 shift = float2(v.shift);
      float3 offset = float3(marks.origin.xyz - frame.cameraCell.xyz);
      float3 position = offset + float3(v.position) + marks.right.xyz * shift.x
        + marks.up.xyz * shift.y - frame.cameraFraction.xyz;
      // A label's text is brought a little towards the camera, where it is seen at the same
      // place, so that it is drawn over its plate.
      if (v.uv.x >= 0) { position *= 0.998; }
      OverlayVaryings out;
      out.position = frame.viewProjection * float4(position, 1);
      out.uv = float2(v.uv);
      float3 color = float3(v.color.rgb) / 255;
      out.color = float4(encodedMaths ? color : linearFromEncoded(color), float(v.color.a) / 255);
      return out;
    }

    fragment float4 overlayFragment(
      OverlayVaryings in [[stage_in]], texture2d<float> label [[texture(0)]]
    ) {
      if (in.uv.x < 0) { return in.color; }
      constexpr sampler smooth(filter::linear, address::clamp_to_zero);
      float coverage = label.sample(smooth, in.uv).r;
      if (coverage < 0.004) { discard_fragment(); }
      return float4(in.color.rgb, coverage);
    }
    """
}
