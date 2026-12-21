// 文档 https://github.com/hooke007/mpv_PlayKit/wiki/4_GLSL

/*

LICENSE:
  --- RAW ver.
  https://github.com/El-Greco1541/FlexAgX/blob/main/LICENSE

*/


//!PARAM InputEncoding
//!DESC Input display transfer curve
//!TYPE ENUM int
FA_SRGB
FA_GAMMA22

//!PARAM OutputEncoding
//!DESC Output display transfer curve
//!TYPE ENUM int
FA_SRGB
FA_GAMMA22

//!PARAM OverallStrength
//!DESC Master strength (percent)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 100.0
50.0

//!PARAM Dithering
//!DESC Enable FlexAgX output dithering
//!TYPE int
//!MINIMUM 0
//!MAXIMUM 1
1

//!PARAM DitherDepth
//!DESC FlexAgX dither target depth
//!TYPE ENUM int
FA_DITHER_8
FA_DITHER_10
FA_DITHER_FP16

//!PARAM BrightnessOffset
//!DESC Manual exposure offset in EV
//!TYPE float
//!MINIMUM -3.0
//!MAXIMUM 3.0
0.0

//!PARAM AutoHighlightKnee
//!DESC Automatically derive the highlight knee
//!TYPE int
//!MINIMUM 0
//!MAXIMUM 1
1

//!PARAM HighlightKnee
//!DESC Manual highlight knee
//!TYPE float
//!MINIMUM 0.40
//!MAXIMUM 0.55
0.5

//!PARAM ShadowPreservation
//!DESC Shadow detail strength (percent)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 100.0
100.0

//!PARAM HueRestoration
//!DESC Oklab hue restoration (percent)
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 100.0
100.0

//!PARAM GamutRolloffStart
//!DESC Vivid colour compression start
//!TYPE float
//!MINIMUM 0.60
//!MAXIMUM 0.95
0.8

//!PARAM ColorTemp
//!DESC Manual white point temperature
//!TYPE float
//!MINIMUM 2000.0
//!MAXIMUM 12000.0
6500.0

//!PARAM AutoWhiteBalance
//!DESC Enable automatic white balance
//!TYPE int
//!MINIMUM 0
//!MAXIMUM 1
0

//!PARAM AWBAggressiveness
//!DESC Automatic white balance aggressiveness
//!TYPE float
//!MINIMUM 0.0
//!MAXIMUM 1.0
0.7

//!PARAM PTS
//!DESC Current frame presentation timestamp
//!TYPE DYNAMIC float
0.0

//!PARAM PlaybackSpeed
//!DESC Current playback speed
//!TYPE DYNAMIC float
//!MINIMUM 0.01
//!MAXIMUM 16.0
1.0

//!PARAM ResetEpoch
//!DESC Persistent-state reset generation
//!TYPE DYNAMIC int
//!MINIMUM 0
//!MAXIMUM 2147483647
0


//!BUFFER FA_STATE
//!VAR uint fa_hist[259]
//!VAR float fa_hist_smooth[256]
//!VAR float fa_hist_ref[256]
//!VAR vec4 fa_state[3]
//!VAR float fa_lut[1024]
//!VAR vec4 fa_wb
//!VAR vec4 fa_awb_state[4]
//!VAR uint fa_state_magic
//!VAR int fa_state_epoch
//!VAR float fa_last_pts
//!STORAGE

//!BUFFER FA_AWB_GROUPS
//!VAR vec4 fa_awb_groups[81920]
//!STORAGE


//!HOOK OUTPUT
//!BIND FA_STATE
//!SAVE FA_INIT
//!DESC [FlexAgX_RT] (v2.0) initialize persistent state
//!WIDTH 256
//!HEIGHT 1
//!COMPUTE 256 1 256 1

const uint FA_MAGIC = 0x46414758u;

void hook() {
    uint lane = gl_LocalInvocationID.x;
    bool reset = (fa_state_magic != FA_MAGIC) || (fa_state_epoch != ResetEpoch);

    if (reset) {
        for (uint i = lane; i < 259u; i += 256u)
            fa_hist[i] = 0u;
        fa_hist_smooth[lane] = 0.0;
        fa_hist_ref[lane] = 0.0;

        if (lane < 3u)
            fa_state[lane] = vec4(0.0);
        if (lane == 0u)
            fa_state[0] = vec4(0.0, 0.50, 0.0, 0.0);
        if (lane == 1u)
            fa_state[1] = vec4(0.0, 0.0, 0.0, 4.026069);

        for (uint i = lane; i < 1024u; i += 256u)
            fa_lut[i] = float(i) / 1023.0;

        if (lane < 4u)
            fa_awb_state[lane] = vec4(0.0);
        if (lane == 0u) {
            fa_wb = vec4(1.0, 1.0, 1.0, 0.0);
            fa_last_pts = PTS;
        }
    }

    barrier();
    if (reset && lane == 0u) {
        fa_state_epoch = ResetEpoch;
        fa_state_magic = FA_MAGIC;
    }

    imageStore(out_image, ivec2(gl_GlobalInvocationID.xy), vec4(reset ? 1.0 : 0.0));
}

//!HOOK OUTPUT
//!BIND HOOKED
//!BIND FA_STATE
//!BIND FA_AWB_GROUPS
//!SAVE FA_STATS_OUTPUT
//!DESC [FlexAgX_RT] (v2.0) collect scene statistics
//!COMPUTE 128 128 16 16

#define _FA_LOG_MIN (-12.47393)
#define _FA_LOG_RANGE (16.499999)
#define _FA_HIST_BINS (256)
#define _FA_HIST_WEIGHT_SCALE (64.0)
#define _FA_HIST_WEIGHT_FALLOFF (0.85)
#define _FA_AWB_TILE (8)
#define _FA_AWB_DARK_MIN (0.0015)
#define _FA_AWB_BRIGHT_MIN (0.50)
#define _FA_AWB_CLIP_MAX (0.985)
#define _FA_AWB_E1_CAP (0.5)
#define _FA_AWB_EDGE_MIN (0.02)
#define _FA_CLIP_MAX (0.985)
#define _FA_AWB_MAX_GROUPS (16384)

const vec3 FA_LUMA = vec3(0.2126, 0.7152, 0.0722);

shared uint fa_p1_bins[256];
shared uint fa_p1_valid;
shared uint fa_p1_bright;
shared uint fa_p1_samples;
shared vec4 fa_awb_red[256];

float FA_SRGBDecode1(float c) {
    c = max(c, 0.0);
    return (c <= 0.04045) ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4);
}

float FA_SRGBEncode1(float l) {
    return (l <= 0.0031308)
        ? 12.92 * l
        : 1.055 * pow(max(l, 0.0), 1.0 / 2.4) - 0.055;
}

float FA_GammaDecode1(float c) {
    return pow(max(c, 0.0), 2.2);
}

float FA_GammaEncode1(float l) {
    return pow(max(l, 0.0), 1.0 / 2.2);
}

float FA_InputDecode1(float c) {
    return (InputEncoding == FA_SRGB)
        ? FA_SRGBDecode1(c)
        : FA_GammaDecode1(c);
}

float FA_InputEncode1(float l) {
    return (InputEncoding == FA_SRGB)
        ? FA_SRGBEncode1(l)
        : FA_GammaEncode1(l);
}

vec3 FA_Decode(vec3 c) {
    return vec3(FA_InputDecode1(c.r),
                FA_InputDecode1(c.g),
                FA_InputDecode1(c.b));
}

vec3 FA_EncodeInput(vec3 c) {
    return vec3(FA_InputEncode1(c.r),
                FA_InputEncode1(c.g),
                FA_InputEncode1(c.b));
}

bool FA_InBounds(ivec2 p) {
    return p.x >= 0 && p.y >= 0
        && p.x < int(HOOKED_size.x)
        && p.y < int(HOOKED_size.y);
}

vec4 FA_Source(ivec2 p) {
    return HOOKED_tex(HOOKED_map(p));
}

void hook() {
    const int tile = 8;
    uint lane = gl_LocalInvocationID.y * 16u + gl_LocalInvocationID.x;
    ivec2 tileBase = ivec2(gl_GlobalInvocationID.xy) * tile;

    if (OverallStrength <= 0.0) {
        for (int y = 0; y < tile; ++y) {
            for (int x = 0; x < tile; ++x) {
                ivec2 p = tileBase + ivec2(x, y);
                if (FA_InBounds(p))
                    imageStore(out_image, p, FA_Source(p));
            }
        }
        return;
    }

    fa_p1_bins[lane] = 0u;
    if (lane == 0u) {
        fa_p1_valid = 0u;
        fa_p1_bright = 0u;
        fa_p1_samples = 0u;
    }
    barrier();

    vec4 a0 = vec4(0.0);
    vec4 a1 = vec4(0.0);
    vec4 a2 = vec4(0.0);
    vec4 a3 = vec4(0.0);
    vec4 a4 = vec4(0.0);

    vec3 rowC[9];
    float rowW[9];
    uint rowV[9];
    float rowRD[9];
    vec3 prevC[9];
    float prevW[9];
    uint prevV[9];
    float prevRD[9];
    vec3 nextC[9];
    uint colB[9];
    float rowA[9];
    float nextA[9];

    float sceneEVPrev = fa_state[1].y;
    float initPrev = fa_state[1].x;
    if (sceneEVPrev <= -1.0e30 || sceneEVPrev >= 1.0e30)
        sceneEVPrev = 0.0;

    float sceneLuma = (initPrev > 0.5)
        ? exp2(clamp(sceneEVPrev, _FA_LOG_MIN, 4.026069))
        : 0.05;
    float awbBrightMin = mix(
        0.08, _FA_AWB_BRIGHT_MIN,
        smoothstep(0.08, _FA_AWB_BRIGHT_MIN, sceneLuma * 4.0));
    float awbEdgeMin = mix(
        0.002, _FA_AWB_EDGE_MIN,
        smoothstep(0.002, _FA_AWB_EDGE_MIN, sceneLuma * 8.0));

    vec2 halfSize = 0.5 * HOOKED_size;
    float invDiag2 = 1.0 / dot(halfSize, halfSize);
    float minLin = exp2(_FA_LOG_MIN);

    for (int ci = 0; ci <= tile; ++ci) {
        ivec2 p = tileBase + ivec2(ci, 0);
        colB[ci] = FA_InBounds(p) ? 1u : 0u;
    }

    for (int ci = 0; ci <= tile; ++ci) {
        ivec2 p0 = tileBase + ivec2(ci, 0);
        ivec2 p1 = tileBase + ivec2(ci, 1);
        vec4 c0 = (colB[ci] != 0u && FA_InBounds(p0))
            ? FA_Source(p0) : vec4(0.0);
        vec4 c1 = (colB[ci] != 0u && FA_InBounds(p1))
            ? FA_Source(p1) : vec4(0.0);
        rowC[ci] = max(FA_Decode(c0.rgb), vec3(0.0));
        nextC[ci] = max(FA_Decode(c1.rgb), vec3(0.0));
        rowA[ci] = c0.a;
        nextA[ci] = c1.a;
    }

    for (int sy = 0; sy <= tile; ++sy) {
        bool rowB0 = tileBase.y + sy < int(HOOKED_size.y);
        bool rowB1 = tileBase.y + sy + 1 < int(HOOKED_size.y);

        for (int sx = 0; sx <= tile; ++sx) {
            bool inB = rowB0 && colB[sx] != 0u;
            vec3 c = inB ? rowC[sx] : vec3(0.0);
            vec2 offset = vec2(tileBase + ivec2(sx, sy)) + vec2(0.5) - halfSize;
            float w = inB
                ? clamp(1.0 - _FA_HIST_WEIGHT_FALLOFF * dot(offset, offset) * invDiag2, 0.0, 1.0)
                : 0.0;
            float Y = dot(c, FA_LUMA);
            float cMax = max(c.r, max(c.g, c.b));
            float cMin = min(c.r, min(c.g, c.b));
            bool valid = inB
                && Y > _FA_AWB_DARK_MIN
                && cMax < _FA_AWB_CLIP_MAX;

            float rollApp = inB
                ? min(1.0 - smoothstep(0.80, 0.97, cMax),
                      smoothstep(0.0, 0.02, cMin))
                : 0.0;
            float wA = w * rollApp;
            bool interior = sx < tile && sy < tile;

            if (interior && inB) {
                ivec2 outPos = tileBase + ivec2(sx, sy);
                vec4 copied = vec4(clamp(FA_EncodeInput(c), 0.0, 1.0), rowA[sx]);
                imageStore(out_image, outPos, copied);

                uint sampleWeight = uint(w * _FA_HIST_WEIGHT_SCALE + 0.5);
                atomicAdd(fa_p1_samples, sampleWeight);
                if (cMax > 0.0) {
                    float index = (log2(max(Y, minLin)) - _FA_LOG_MIN)
                        * float(_FA_HIST_BINS) / _FA_LOG_RANGE;
                    int bin = clamp(int(floor(index)), 0, _FA_HIST_BINS - 1);
                    atomicAdd(fa_p1_bins[bin], sampleWeight);
                    atomicAdd(fa_p1_valid, sampleWeight);
                    if (cMax >= _FA_CLIP_MAX)
                        atomicAdd(fa_p1_bright, sampleWeight);
                }

                if (AutoWhiteBalance != 0) {
                    bool bR = colB[sx + 1] != 0u && rowB0;
                    bool bD = colB[sx] != 0u && rowB1;
                    bool bX = colB[sx + 1] != 0u && rowB1;
                    vec3 cA = c;
                    float nA = 1.0;
                    if (bR) { cA += rowC[sx + 1]; nA += 1.0; }
                    if (bD) { cA += nextC[sx]; nA += 1.0; }
                    if (bX) { cA += nextC[sx + 1]; nA += 1.0; }
                    cA = max(cA / nA, vec3(0.0));

                    float YA = dot(cA, FA_LUMA);
                    valid = YA > _FA_AWB_DARK_MIN
                        && max(cA.r, max(cA.g, cA.b)) < _FA_AWB_CLIP_MAX;

                    if (valid) {
                        vec3 cc = cA;
                        float ccMax = max(cc.r, max(cc.g, cc.b));
                        if (ccMax > _FA_AWB_E1_CAP) {
                            cc *= mix(1.0, _FA_AWB_E1_CAP / ccMax,
                                clamp((ccMax - _FA_AWB_E1_CAP) * 10.0, 0.0, 1.0));
                        }

                        vec3 cc3 = cc * cc * cc;
                        float invSum = 1.0 / max(cc.r + cc.g + cc.b, 1.0e-6);
                        float rn = cc.r * invSum;
                        float bn = cc.b * invSum;
                        a0 += wA * vec4(1.0, cc3);
                        float rnC = rn - 1.0 / 3.0;
                        float bnC = bn - 1.0 / 3.0;
                        a3 += wA * vec4(0.0, rn, rnC * rnC, bn);
                        a4 += wA * vec4(bnC * bnC, YA, 0.0, 0.0);

                        if (YA >= awbBrightMin) {
                            float cMaxB = max(cA.r, max(cA.g, cA.b));
                            float nu = min(cA.r, min(cA.g, cA.b)) / max(cMaxB, 1.0e-6);
                            float nu4 = nu * nu * nu * nu;
                            a1 += wA * nu4 * vec4(cA, 1.0);
                        }
                    }
                    a4.w += w;
                }
            }

            rowW[sx] = w;
            rowV[sx] = valid ? 1u : 0u;
            rowRD[sx] = rollApp;
        }

        if (AutoWhiteBalance != 0) {
            if (sy < tile) {
                for (int ei = 1; ei <= tile; ++ei) {
                    if (rowV[ei] != 0u && rowV[ei - 1] != 0u) {
                        vec3 dRaw = rowC[ei] - rowC[ei - 1];
                        float dMag = max(abs(dRaw.r), max(abs(dRaw.g), abs(dRaw.b)));
                        if (dMag >= awbEdgeMin) {
                            if (dot(dRaw, FA_LUMA) < 0.0)
                                dRaw = -dRaw;
                            float ew = 0.5 * (rowW[ei] + rowW[ei - 1])
                                * max(rowRD[ei], rowRD[ei - 1]);
                            a2 += ew * vec4(dRaw, 1.0);
                            a3.x += ew * abs(dot(dRaw, FA_LUMA));
                            a4.z += ew * length(dRaw);
                        }
                    }
                }
            }
            if (sy > 0) {
                for (int vi = 0; vi < tile; ++vi) {
                    if (rowV[vi] != 0u && prevV[vi] != 0u) {
                        vec3 dRaw = rowC[vi] - prevC[vi];
                        float dMag = max(abs(dRaw.r), max(abs(dRaw.g), abs(dRaw.b)));
                        if (dMag >= awbEdgeMin) {
                            if (dot(dRaw, FA_LUMA) < 0.0)
                                dRaw = -dRaw;
                            float ew = 0.5 * (rowW[vi] + prevW[vi])
                                * max(rowRD[vi], prevRD[vi]);
                            a2 += ew * vec4(dRaw, 1.0);
                            a3.x += ew * abs(dot(dRaw, FA_LUMA));
                            a4.z += ew * length(dRaw);
                        }
                    }
                }
            }
        }

        if (sy < tile) {
            for (int ci = 0; ci <= tile; ++ci) {
                prevC[ci] = rowC[ci];
                prevW[ci] = rowW[ci];
                prevV[ci] = rowV[ci];
                prevRD[ci] = rowRD[ci];
                rowC[ci] = nextC[ci];
                rowA[ci] = nextA[ci];
            }

            int py = tileBase.y + sy + 2;
            for (int ci = 0; ci <= tile; ++ci) {
                ivec2 p = tileBase + ivec2(ci, sy + 2);
                bool inRange = py < int(HOOKED_size.y) && colB[ci] != 0u;
                vec4 sampleColor = inRange ? FA_Source(p) : vec4(0.0);
                nextC[ci] = max(FA_Decode(sampleColor.rgb), vec3(0.0));
                nextA[ci] = sampleColor.a;
            }
        }
    }

    barrier();

    uint count = fa_p1_bins[lane];
    if (count != 0u)
        atomicAdd(fa_hist[lane], count);
    if (lane == 0u) {
        if (fa_p1_valid != 0u)
            atomicAdd(fa_hist[256], fa_p1_valid);
        if (fa_p1_bright != 0u)
            atomicAdd(fa_hist[257], fa_p1_bright);
        if (fa_p1_samples != 0u)
            atomicAdd(fa_hist[258], fa_p1_samples);
    }

    if (AutoWhiteBalance != 0) {
        uint groupX = (uint(HOOKED_size.x) + 127u) / 128u;
        uint groupIndex = gl_WorkGroupID.y * groupX + gl_WorkGroupID.x;

        fa_awb_red[lane] = a0;
        barrier();
        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lane < step)
                fa_awb_red[lane] += fa_awb_red[lane + step];
            barrier();
        }
        if (lane == 0u && groupIndex < uint(_FA_AWB_MAX_GROUPS))
            fa_awb_groups[groupIndex * 5u + 0u] = fa_awb_red[0];

        fa_awb_red[lane] = a1;
        barrier();
        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lane < step)
                fa_awb_red[lane] += fa_awb_red[lane + step];
            barrier();
        }
        if (lane == 0u && groupIndex < uint(_FA_AWB_MAX_GROUPS))
            fa_awb_groups[groupIndex * 5u + 1u] = fa_awb_red[0];

        fa_awb_red[lane] = a2;
        barrier();
        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lane < step)
                fa_awb_red[lane] += fa_awb_red[lane + step];
            barrier();
        }
        if (lane == 0u && groupIndex < uint(_FA_AWB_MAX_GROUPS))
            fa_awb_groups[groupIndex * 5u + 2u] = fa_awb_red[0];

        fa_awb_red[lane] = a3;
        barrier();
        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lane < step)
                fa_awb_red[lane] += fa_awb_red[lane + step];
            barrier();
        }
        if (lane == 0u && groupIndex < uint(_FA_AWB_MAX_GROUPS))
            fa_awb_groups[groupIndex * 5u + 3u] = fa_awb_red[0];

        fa_awb_red[lane] = a4;
        barrier();
        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lane < step)
                fa_awb_red[lane] += fa_awb_red[lane + step];
            barrier();
        }
        if (lane == 0u && groupIndex < uint(_FA_AWB_MAX_GROUPS))
            fa_awb_groups[groupIndex * 5u + 4u] = fa_awb_red[0];
    }
}

//!HOOK OUTPUT
//!BIND FA_STATE
//!SAVE FA_STATE_PASS
//!DESC [FlexAgX_RT] (v2.0) update exposure and tone LUT
//!WIDTH 256
//!HEIGHT 1
//!COMPUTE 256 1 256 1

#define _FA_LOG_MIN (-12.47393)
#define _FA_LOG_MAX (4.026069)
#define _FA_LOG_RANGE (16.499999)
#define _FA_DISPLAY_GAMMA (2.4)
#define _FA_EGREY_SRGB (-2.538048)
#define _FA_EGREY_GAMMA22 (-2.786040)
#define _FA_KNEE_MIN (0.40)
#define _FA_KNEE_MAX (0.55)
#define _FA_KNEE_TAIL_MAX_EV (2.0)
#define _FA_KNEE_E90_LO (-6.0)
#define _FA_KNEE_E90_HI (0.0)
#define _FA_U_B (0.05126)
#define _FA_LUT_SIZE (1024)
#define _FA_LUT_DOMAIN (1.0)
#define _FA_GAIN_LIMIT (3.0)
#define _FA_HIST_BINS (256)
#define _FA_AE_TAU_HIST (0.30)
#define _FA_AE_TAU_BRIGHT (0.40)
#define _FA_AE_TAU_DARK (1.20)
#define _FA_AE_DEADBAND (0.03)
#define _FA_AE_RATE (3.0)
#define _FA_AE_RATE_CUT (9.0)
#define _FA_AE_CUT_DIST (0.22)
#define _FA_AE_CUT_CONFIRM (0.12)
#define _FA_AE_CUT_BOOST_TAU (0.55)
#define _FA_AE_CUT_SNAP (0.80)
#define _FA_AE_KNEE_TAU (0.60)
#define _FA_AE_MIN_T (64)
#define _FA_AE_EV_LIMIT (1.5)
#define _FA_AE_CLIP_LO (0.012)
#define _FA_AE_CLIP_HI (0.12)
#define _FA_AE_KEY_DARK_BIAS (0.60)
#define _FA_AE_KEY_DARK_LO (-9.0)
#define _FA_AE_KEY_DARK_HI (-4.0)
#define _FA_AE_KEY_BRIGHT_BIAS (0.35)
#define _FA_AE_KEY_BRIGHT_LO (0.0)
#define _FA_AE_KEY_BRIGHT_HI (3.0)
#define _FA_AE_TOP_HEADROOM (0.75)
#define _FA_AE_TOP_PULL (0.60)
#define _FA_AE_TOP_TAU (0.50)
#define _FA_AE_TOP_TAU_CUT (0.10)
#define _FA_AE_DARK_GATE_LO (-11.5)
#define _FA_AE_DARK_GATE_HI (-8.5)
#define _FA_AE_P_MID (0.50)
#define _FA_AE_P_HIGH (0.90)
#define _FA_AE_P_TOP (0.995)
#define _FA_SHOULDER_MAX_CODE_SLOPE (2.0)
#define _FA_SHOULDER_MIN_JOIN (0.10)
#define _FA_SHOULDER_SLOPE_SAMPLES (256)
#define _FA_SHOULDER_JOIN_SEARCH_STEPS (10)
#define _FA_FULLRAMP_GUARD_MULT (3.0)
#define _FA_FULLRAMP_MIN_REF (0.5)
#define _FA_FULLRAMP_MIN_REF_CODE (4.0)
#define _FA_WB_CHROMA_MAX (0.20)
#define _FA_WB_CHROMA_EXCESS (0.3)
#define _FA_LN2 (0.6931471805599453)
#define _FA_EPS_LUMA (1.0e-4)
#define _FA_EPS_RATIO (1.0e-6)

const vec3 FA_LUMA = vec3(0.2126, 0.7152, 0.0722);
const vec3 FA_WB_REFERENCE_LMS = vec3(1.0106792805, 1.0017568775, 1.0211812566);

shared uint fa_hist_shared[256];
shared float fa_smooth_shared[256];
shared float fa_ref_shared[256];
shared uint fa_total;
shared int fa_state_fail;
shared int fa_update_hist_ref;
shared float fa_state_gain;
shared float fa_state_join;
shared float fa_lut_shared[1024];
shared float fa_lut_native[1024];

float FA_SRGBDecode1(float c) {
    c = max(c, 0.0);
    return (c <= 0.04045) ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

float FA_SRGBEncode1(float l) {
    return (l <= 0.0031308) ? 12.92 * l : 1.055 * pow(max(l, 0.0), 1.0 / 2.4) - 0.055;
}

float FA_GammaDecode1(float c) {
    return pow(max(c, 0.0), 2.2);
}

float FA_GammaEncode1(float l) {
    return pow(max(l, 0.0), 1.0 / 2.2);
}

float FA_InputDecode1(float c) {
    return (InputEncoding == FA_SRGB) ? FA_SRGBDecode1(c) : FA_GammaDecode1(c);
}

float FA_InputEncode1(float l) {
    return (InputEncoding == FA_SRGB) ? FA_SRGBEncode1(l) : FA_GammaEncode1(l);
}

float FA_OutputEncode1(float l) {
    return (OutputEncoding == FA_SRGB) ? FA_SRGBEncode1(l) : FA_GammaEncode1(l);
}

vec3 FA_Decode(vec3 c) {
    return vec3(FA_InputDecode1(c.r), FA_InputDecode1(c.g), FA_InputDecode1(c.b));
}

vec3 FA_Encode(vec3 c) {
    return vec3(FA_OutputEncode1(c.r), FA_OutputEncode1(c.g), FA_OutputEncode1(c.b));
}

bool FA_Finite1(float v) {
    return v > -1.0e30 && v < 1.0e30;
}

float FA_AgxPolynomial(float x) {
    float x2 = x * x;
    float x3 = x2 * x;
    float x4 = x3 * x;
    float x5 = x4 * x;
    float x6 = x5 * x;
    return 15.5 * x6 - 40.14 * x5 + 31.96 * x4
         - 6.868 * x3 + 0.4298 * x2 + 0.1191 * x - 0.00232;
}

float FA_DisplayGamma() {
    return (OutputEncoding == FA_SRGB) ? _FA_DISPLAY_GAMMA : 2.2;
}

float FA_NW() {
    return pow(max(FA_AgxPolynomial(1.0), 0.0), FA_DisplayGamma());
}

float FA_Dn(float s) {
    if (s <= 0.0)
        return 0.0;
    float xs = clamp((log2(s) - _FA_LOG_MIN) / _FA_LOG_RANGE, 0.0, 1.0);
    return pow(max(FA_AgxPolynomial(xs), 0.0), FA_DisplayGamma()) / FA_NW();
}

float FA_Native(float u, float gain) {
    return (u <= 0.0) ? 0.0 : FA_Dn(gain * u);
}

float FA_PolyDeriv(float x) {
    float x2 = x * x;
    float x3 = x2 * x;
    float x4 = x3 * x;
    float x5 = x4 * x;
    return 93.0 * x5 - 200.7 * x4 + 127.84 * x3 - 20.604 * x2 + 0.8596 * x + 0.1191;
}

float FA_DnDeriv(float s) {
    if (s <= exp2(_FA_LOG_MIN) || s >= exp2(_FA_LOG_MAX))
        return 0.0;
    float xs = (log2(s) - _FA_LOG_MIN) / _FA_LOG_RANGE;
    float p = max(FA_AgxPolynomial(xs), 0.0);
    float g = FA_DisplayGamma();
    return g * pow(p, g - 1.0) * FA_PolyDeriv(xs) / (s * _FA_LN2 * _FA_LOG_RANGE * FA_NW());
}

float FA_NativeSlope(float u, float gain) {
    return (u <= 0.0) ? 0.0 : gain * FA_DnDeriv(gain * u);
}

float FA_Hermite(float x, float x0, float x1,
                 float y0, float y1, float m0, float m1) {
    float dx = x1 - x0;
    float t = (x - x0) / dx;
    float t2 = t * t;
    float t3 = t2 * t;
    return (2.0 * t3 - 3.0 * t2 + 1.0) * y0
         + (t3 - 2.0 * t2 + t) * dx * m0
         + (-2.0 * t3 + 3.0 * t2) * y1
         + (t3 - t2) * dx * m1;
}

float FA_HermiteDeriv(float x, float x0, float x1,
                      float y0, float y1, float m0, float m1) {
    float dx = x1 - x0;
    float t = (x - x0) / dx;
    float t2 = t * t;
    return ((6.0 * t2 - 6.0 * t) * y0
         + (3.0 * t2 - 4.0 * t + 1.0) * dx * m0
         + (-6.0 * t2 + 6.0 * t) * y1
         + (3.0 * t2 - 2.0 * t) * dx * m1) / dx;
}

float FA_BaseCurve(float u, float gain) {
    float n = FA_Native(u, gain);
    if (u < _FA_U_B) {
        float nb = FA_Native(_FA_U_B, gain);
        float secant = nb / _FA_U_B;
        float db = FA_NativeSlope(_FA_U_B, gain);
        float m0 = min(1.0, 3.0 * secant);
        float m1 = min(db, 3.0 * secant);
        float toe = FA_Hermite(u, 0.0, _FA_U_B, 0.0, nb, m0, m1);
        n = mix(n, toe, ShadowPreservation / 100.0);
    }
    return n;
}

float FA_BaseCurveSlope(float u, float gain) {
    if (u <= 0.0)
        return 0.0;
    float alpha = ShadowPreservation / 100.0;
    if (alpha <= 0.0 || u >= _FA_U_B)
        return FA_NativeSlope(u, gain);

    float nb = FA_Native(_FA_U_B, gain);
    float secant = nb / _FA_U_B;
    float db = FA_NativeSlope(_FA_U_B, gain);
    float m0 = min(1.0, 3.0 * secant);
    float m1 = min(db, 3.0 * secant);
    float nativeDeriv = FA_NativeSlope(u, gain);
    float toeDeriv = FA_HermiteDeriv(u, 0.0, _FA_U_B, 0.0, nb, m0, m1);
    return mix(nativeDeriv, toeDeriv, alpha);
}

float FA_ResolveKneeJoin(float uK, float gain) {
    uK = min(uK, 0.85);
    float y0 = FA_BaseCurve(uK, gain);
    float slope0 = FA_BaseCurveSlope(uK, gain);
    float secantH = (1.0 - y0) / max(1.0 - uK, _FA_EPS_RATIO);
    if (slope0 > 3.0 * secantH && uK < 0.85) {
        float lo = uK;
        float hi = 0.85;
        for (int i = 0; i < 24; ++i) {
            float mid = 0.5 * (lo + hi);
            float ym = FA_BaseCurve(mid, gain);
            float sm = FA_BaseCurveSlope(mid, gain);
            float sc = (1.0 - ym) / max(1.0 - mid, _FA_EPS_RATIO);
            if (sm > 3.0 * sc)
                lo = mid;
            else
                hi = mid;
        }
        uK = hi;
    }
    return uK;
}

void FA_ShoulderTangents(float gain, float uK,
                         out float y0, out float m0) {
    y0 = FA_BaseCurve(uK, gain);
    float slope0 = FA_BaseCurveSlope(uK, gain);
    float secantH = (1.0 - y0) / max(1.0 - uK, _FA_EPS_RATIO);
    m0 = clamp(slope0, 0.0, 3.0 * secantH);
}

float FA_ComposedCurveEx(float u, float gain, float uK,
                         float y0, float m0) {
    if (u <= 0.0)
        return 0.0;
    if (u >= 1.0)
        return 1.0;
    if (u > uK)
        return FA_Hermite(u, uK, 1.0, y0, 1.0, m0, 0.0);
    return FA_BaseCurve(u, gain);
}

float FA_EncodedShoulderMaxSlope(float gain, float uK) {
    float y0;
    float m0;
    FA_ShoulderTangents(gain, uK, y0, m0);

    float firstCode = clamp(
        FA_InputEncode1(uK), 1.0 / 255.0, 0.999);
    float previousCode = firstCode;
    float previousOutput = FA_OutputEncode1(
        FA_Hermite(FA_InputDecode1(firstCode), uK, 1.0,
                   y0, 1.0, m0, 0.0));
    float maximumSlope = 0.0;

    for (int i = 1; i <= _FA_SHOULDER_SLOPE_SAMPLES; ++i) {
        float inputCode = mix(firstCode, 1.0,
                              float(i) / float(_FA_SHOULDER_SLOPE_SAMPLES));
        float inputLinear = FA_InputDecode1(inputCode);
        float outputLinear = FA_Hermite(
            inputLinear, uK, 1.0, y0, 1.0, m0, 0.0);
        float outputCode = FA_OutputEncode1(outputLinear);
        float slope = (outputCode - previousOutput)
            / max(inputCode - previousCode, _FA_EPS_RATIO);
        maximumSlope = max(maximumSlope, slope);
        previousCode = inputCode;
        previousOutput = outputCode;
    }
    return maximumSlope;
}

float FA_ChooseKneeJoin(float gain, float knee) {
    float requestedJoin = min(knee / max(gain, _FA_EPS_LUMA), 0.85);
    float desiredJoin = FA_ResolveKneeJoin(requestedJoin, gain);
    if (FA_EncodedShoulderMaxSlope(gain, desiredJoin)
            <= _FA_SHOULDER_MAX_CODE_SLOPE)
        return desiredJoin;

    float low = FA_ResolveKneeJoin(
        min(desiredJoin, _FA_SHOULDER_MIN_JOIN), gain);
    if (low > desiredJoin)
        low = desiredJoin;
    if (FA_EncodedShoulderMaxSlope(gain, low)
            > _FA_SHOULDER_MAX_CODE_SLOPE)
        return low;

    float high = desiredJoin;
    for (int i = 0; i < _FA_SHOULDER_JOIN_SEARCH_STEPS; ++i) {
        float mid = 0.5 * (low + high);
        float candidate = FA_ResolveKneeJoin(mid, gain);
        if (FA_EncodedShoulderMaxSlope(gain, candidate)
                <= _FA_SHOULDER_MAX_CODE_SLOPE)
            low = candidate;
        else
            high = mid;
    }
    return low;
}

void FA_LutSpan(float x, out int i0, out int i1, out float t) {
    float fi = clamp(x, 0.0, float(_FA_LUT_SIZE - 1));
    i0 = int(fi);
    i1 = min(i0 + 1, _FA_LUT_SIZE - 1);
    t = fi - float(i0);
}

float FA_LutSampleShared(float x) {
    int i0;
    int i1;
    float t;
    FA_LutSpan(x, i0, i1, t);
    return mix(fa_lut_shared[i0], fa_lut_shared[i1], t);
}

float FA_LutSampleNative(float x) {
    int i0;
    int i1;
    float t;
    FA_LutSpan(x, i0, i1, t);
    return mix(fa_lut_native[i0], fa_lut_native[i1], t);
}

void FA_FillLutShared(uint lane, float gain, float uK,
                      float y0, float m0) {
    for (uint i = lane; i < uint(_FA_LUT_SIZE); i += 256u) {
        float u = _FA_LUT_DOMAIN
            * float(i) / float(_FA_LUT_SIZE - 1);
        fa_lut_shared[i] = FA_ComposedCurveEx(u, gain, uK, y0, m0);
    }
}

float FA_SignedCbrt(float c) {
    return sign(c) * pow(abs(c), 1.0 / 3.0);
}

vec3 FA_OklabFromLinear(vec3 rgb) {
    vec3 lms = vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
    vec3 lmsP = vec3(
        FA_SignedCbrt(lms.x),
        FA_SignedCbrt(lms.y),
        FA_SignedCbrt(lms.z));
    return vec3(
        dot(vec3(0.2104542553, 0.7936177850, -0.0040720468), lmsP),
        dot(vec3(1.9779984951, -2.4285922050, 0.4505937099), lmsP),
        dot(vec3(0.0259040371, 0.7827717662, -0.8086757660), lmsP));
}

vec3 FA_LinearFromOklab(vec3 lab) {
    float L = lab.x;
    float a = lab.y;
    float b = lab.z;
    float lp = L + 0.3963377774 * a + 0.2158037573 * b;
    float mp = L - 0.1055613458 * a - 0.0638541728 * b;
    float sp = L - 0.0894841775 * a - 1.2914855480 * b;
    float l = lp * lp * lp;
    float m = mp * mp * mp;
    float s = sp * sp * sp;
    return vec3(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

vec3 FA_Inset(vec3 rgb) {
    return vec3(
        dot(vec3(0.842479062253094, 0.0423282422610123, 0.0423756549057051), rgb),
        dot(vec3(0.0784335999999992, 0.878468636469772, 0.0784336), rgb),
        dot(vec3(0.0792237451477643, 0.0791661274605434, 0.879142973793104), rgb));
}

vec3 FA_Outset(vec3 rgb) {
    return vec3(
        dot(vec3(1.19687900512017, -0.0528968517574562, -0.0529716355144438), rgb),
        dot(vec3(-0.0980208811401368, 1.15190312990417, -0.0980434501171241), rgb),
        dot(vec3(-0.0990297440797205, -0.0989611768448433, 1.15107367264116), rgb));
}

vec3 FA_TempWhiteRGB(float tempK) {
    float u = 1000.0 / tempK;
    float u2 = u * u;
    float u3 = u2 * u;
    float x = (tempK < 4000.0)
        ? -0.2661239 * u3 - 0.2343580 * u2 + 0.8776956 * u + 0.179910
        : -3.0258469 * u3 + 2.1070379 * u2 + 0.2226347 * u + 0.240390;
    float x2 = x * x;
    float x3 = x2 * x;
    float y;
    if (tempK < 2222.0)
        y = -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683;
    else if (tempK < 4000.0)
        y = -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867;
    else
        y = 3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483;

    float invY = 1.0 / max(y, 1.0e-4);
    float X = x * invY;
    float Z = (1.0 - x - y) * invY;
    vec3 w = vec3(
         3.2406255 * X - 1.5372080 - 0.4986286 * Z,
        -0.9689307 * X + 1.8757561 + 0.0415175 * Z,
         0.0557101 * X - 0.2040211 + 1.0569959 * Z);
    w = max(w, vec3(0.0));
    return w / max(dot(w, FA_LUMA), 1.0e-6);
}

vec3 FA_RGBToLMS(vec3 rgb) {
    return vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
}

vec3 FA_ColorTempGain() {
    vec3 white = FA_TempWhiteRGB(clamp(ColorTemp, 1667.0, 25000.0));
    vec3 lab = FA_OklabFromLinear(white);
    float C = sqrt(lab.y * lab.y + lab.z * lab.z);
    if (C > _FA_WB_CHROMA_MAX) {
        float c2 = _FA_WB_CHROMA_MAX
            + (C - _FA_WB_CHROMA_MAX) * _FA_WB_CHROMA_EXCESS;
        lab.yz *= c2 / C;
        white = max(FA_LinearFromOklab(lab), vec3(0.0));
        white /= max(dot(white, FA_LUMA), 1.0e-4);
    }
    return FA_RGBToLMS(white) / FA_WB_REFERENCE_LMS;
}

void FA_LutPath(vec3 rgbIn, out vec3 u,
                out vec3 linearOut, out vec3 codeOut) {
    vec3 w = FA_Inset(vec3(1.0));
    float lutScale = float(_FA_LUT_SIZE - 1) / _FA_LUT_DOMAIN;
    u = clamp(FA_Inset(FA_Decode(rgbIn)) / w,
              vec3(0.0), vec3(_FA_LUT_DOMAIN));
    vec3 outv = vec3(
        FA_LutSampleShared(u.r * lutScale),
        FA_LutSampleShared(u.g * lutScale),
        FA_LutSampleShared(u.b * lutScale));
    linearOut = clamp(max(FA_Outset(outv * w), vec3(0.0)),
                      vec3(0.0), vec3(1.0));
    codeOut = 255.0 * FA_Encode(linearOut);
}

bool FA_ValidateLut() {
    int passed = 1;
    float lutScale = float(_FA_LUT_SIZE - 1) / _FA_LUT_DOMAIN;
    int validationCodes = (DitherDepth == FA_DITHER_8) ? 256 : 1024;
    float inputStep = 255.0 / float(validationCodes - 1);
    vec3 previousCode = vec3(-1.0);
    vec3 previousCodeFloat = vec3(-1.0);
    float previousNativeCode = 0.0;

    for (int i = 0; i < validationCodes; ++i) {
        float c = float(i) / float(validationCodes - 1);
        vec3 u;
        vec3 linearOut;
        vec3 codeOutFloat;
        FA_LutPath(vec3(c), u, linearOut, codeOutFloat);
        vec3 codeOut = round(codeOutFloat);
        float nativeCode = 255.0 * FA_OutputEncode1(
            FA_LutSampleNative(FA_InputDecode1(c) * lutScale));

        if (i > 0) {
            if (any(lessThan(codeOut, previousCode)))
                passed = 0;
            vec3 outSlope = (codeOutFloat - previousCodeFloat) / inputStep;
            if (u.x > fa_state_join
                    && any(greaterThan(
                        outSlope,
                        vec3(_FA_SHOULDER_MAX_CODE_SLOPE + 0.05))))
                passed = 0;

            float nativeSlope = (nativeCode - previousNativeCode) / inputStep;
            float stepLimit = max(_FA_SHOULDER_MAX_CODE_SLOPE + 0.05,
                                  _FA_FULLRAMP_GUARD_MULT * nativeSlope);
            if (nativeSlope < _FA_FULLRAMP_MIN_REF
                    || nativeCode < _FA_FULLRAMP_MIN_REF_CODE) {
                float cPrev = float(i - 1) / float(validationCodes - 1);
                float passSlope = 255.0
                    * (FA_OutputEncode1(FA_InputDecode1(c))
                     - FA_OutputEncode1(FA_InputDecode1(cPrev)))
                    / inputStep;
                stepLimit = max(stepLimit, passSlope);
            }
            if (outSlope.x > stepLimit)
                passed = 0;
        }
        previousCode = codeOut;
        previousCodeFloat = codeOutFloat;
        previousNativeCode = nativeCode;
    }

    for (int greyIndex = 0; greyIndex < 4 && passed != 0; ++greyIndex) {
        float grey = 0.25 * float(greyIndex);
        for (int hueIndex = 0; hueIndex < 6 && passed != 0; ++hueIndex) {
            vec3 hueMask = vec3(1.0, 0.0, 0.0);
            if (hueIndex == 1)
                hueMask = vec3(0.0, 1.0, 0.0);
            else if (hueIndex == 2)
                hueMask = vec3(0.0, 0.0, 1.0);
            else if (hueIndex == 3)
                hueMask = vec3(0.0, 1.0, 1.0);
            else if (hueIndex == 4)
                hueMask = vec3(1.0, 0.0, 1.0);
            else if (hueIndex == 5)
                hueMask = vec3(1.0, 1.0, 0.0);

            vec3 previousChromaCode = vec3(-1.0);
            float previousChromaLuma = -1.0;
            const int chromaSteps = 16;
            float chromaInputCodes = max(
                (1.0 - grey) * 255.0 / float(chromaSteps), _FA_EPS_RATIO);
            for (int s = 0; s <= chromaSteps; ++s) {
                float t = float(s) / float(chromaSteps);
                vec3 chromaRampIn = clamp(
                    vec3(grey) + hueMask * (t * (1.0 - grey)),
                    vec3(0.0), vec3(1.0));
                vec3 chromaU;
                vec3 chromaLinear;
                vec3 chromaCodeOut;
                FA_LutPath(chromaRampIn, chromaU,
                           chromaLinear, chromaCodeOut);
                float chromaLuma = 255.0 * dot(chromaLinear, FA_LUMA);
                if (s > 0) {
                    if (any(greaterThan(
                            previousChromaCode - chromaCodeOut,
                            vec3(3.0 * chromaInputCodes))))
                        passed = 0;
                    if (max(chromaU.x, max(chromaU.y, chromaU.z))
                                <= fa_state_join
                            && previousChromaLuma - chromaLuma
                                > 0.0025 * chromaInputCodes)
                        passed = 0;
                }
                previousChromaCode = chromaCodeOut;
                previousChromaLuma = chromaLuma;
            }
        }
    }

    if (!(fa_lut_shared[0] >= 0.0
            && fa_lut_shared[0] <= 1.000001))
        passed = 0;
    for (int i = 1; i < _FA_LUT_SIZE; ++i) {
        if (!(fa_lut_shared[i] >= fa_lut_shared[i - 1] - _FA_EPS_RATIO)
                || !(fa_lut_shared[i] >= 0.0)
                || !(fa_lut_shared[i] <= 1.000001)) {
            passed = 0;
            break;
        }
    }
    return passed != 0;
}

void hook() {
    uint lane = gl_LocalInvocationID.x;

    if (OverallStrength <= 0.0) {
        if (lane < uint(_FA_HIST_BINS)) {
            fa_hist[lane] = 0u;
            fa_hist_smooth[lane] = 0.0;
            fa_hist_ref[lane] = 0.0;
        }
        if (lane < 3u)
            fa_hist[uint(_FA_HIST_BINS) + lane] = 0u;
        if (lane < 2u)
            fa_state[lane] = vec4(0.0);
        if (lane == 2u)
            fa_state[2] = vec4(0.0, -1.0, -1.0, -1.0);
        if (lane == 0u)
            fa_last_pts = PTS;
        imageStore(out_image, ivec2(lane, 0), vec4(0.0));
        return;
    }

    fa_hist_shared[lane] = fa_hist[lane];
    fa_smooth_shared[lane] = fa_hist_smooth[lane];
    fa_ref_shared[lane] = fa_hist_ref[lane];
    if (!FA_Finite1(fa_smooth_shared[lane])
            || fa_smooth_shared[lane] < 0.0)
        fa_smooth_shared[lane] = 0.0;
    if (!FA_Finite1(fa_ref_shared[lane])
            || fa_ref_shared[lane] < 0.0)
        fa_ref_shared[lane] = 0.0;

    uint histBright = 0u;
    uint histSamples = 0u;
    if (lane == 0u) {
        fa_total = fa_hist[_FA_HIST_BINS];
        histBright = fa_hist[_FA_HIST_BINS + 1];
        histSamples = fa_hist[_FA_HIST_BINS + 2];
    }
    barrier();

    fa_hist[lane] = 0u;
    if (lane < 3u)
        fa_hist[uint(_FA_HIST_BINS) + lane] = 0u;

    float wallDtRaw = (PTS - fa_last_pts) / max(PlaybackSpeed, 0.01);
    bool finiteDt = FA_Finite1(wallDtRaw);
    bool stalled = !finiteDt || wallDtRaw < 0.0 || wallDtRaw > 0.5;
    float total = finiteDt ? clamp(wallDtRaw, 0.0, 0.5) : 0.0;
    bool haveFrame = fa_total >= uint(_FA_AE_MIN_T) && !stalled;
    float invT = 1.0 / max(float(fa_total), 1.0);
    bool initializing = !FA_Finite1(fa_state[1].x)
        || fa_state[1].x <= 0.5;
    float histBlend = initializing
        ? 1.0
        : 1.0 - exp(-total / _FA_AE_TAU_HIST);

    if (lane < uint(_FA_HIST_BINS) && haveFrame) {
        float fresh = float(fa_hist_shared[lane]) * invT;
        fa_smooth_shared[lane] = mix(
            fa_smooth_shared[lane], fresh, histBlend);
    }
    barrier();

    if (lane == 0u) {
        fa_state_fail = 0;
        fa_update_hist_ref = 0;

        float histSum = 0.0;
        for (int i = 0; i < _FA_HIST_BINS; ++i)
            histSum += fa_smooth_shared[i];
        if (!FA_Finite1(histSum) || histSum < 0.0)
            histSum = 0.0;

        float pMid = _FA_LOG_MAX;
        float pHigh = _FA_LOG_MAX;
        float pTop = _FA_LOG_MAX;
        if (histSum > 1.0e-4) {
            const float binWidth = _FA_LOG_RANGE / float(_FA_HIST_BINS);
            float norm = 1.0 / histSum;
            float cumulative = 0.0;
            bool fMid = false;
            bool fHigh = false;
            bool fTop = false;
            for (int i = 0; i < _FA_HIST_BINS; ++i) {
                float h = fa_smooth_shared[i] * norm;
                if (h <= 0.0)
                    continue;
                float previous = cumulative;
                cumulative += h;
                if (!fMid && cumulative >= _FA_AE_P_MID) {
                    pMid = _FA_LOG_MIN
                        + (float(i)
                           + clamp((_FA_AE_P_MID - previous)
                                   / max(h, 1.0e-8), 0.0, 1.0))
                          * binWidth;
                    fMid = true;
                }
                if (!fHigh && cumulative >= _FA_AE_P_HIGH) {
                    pHigh = _FA_LOG_MIN
                        + (float(i)
                           + clamp((_FA_AE_P_HIGH - previous)
                                   / max(h, 1.0e-8), 0.0, 1.0))
                          * binWidth;
                    fHigh = true;
                }
                if (!fTop && cumulative >= _FA_AE_P_TOP) {
                    pTop = _FA_LOG_MIN
                        + (float(i)
                           + clamp((_FA_AE_P_TOP - previous)
                                   / max(h, 1.0e-8), 0.0, 1.0))
                          * binWidth;
                    fTop = true;
                }
            }
            if (!fMid) {
                pMid = _FA_LOG_MAX;
                pHigh = _FA_LOG_MAX;
            } else if (!fHigh) {
                pHigh = pMid;
            }
            if (!fTop)
                pTop = _FA_LOG_MAX;
        }

        float refDist = 0.0;
        if (fa_total > 0u) {
            for (int i = 0; i < _FA_HIST_BINS; ++i) {
                float fresh = float(fa_hist_shared[i]) * invT;
                refDist += abs(fresh - fa_ref_shared[i]);
            }
        }
        float D = 0.5 * refDist;
        if (!FA_Finite1(D))
            D = 0.0;

        vec4 old0 = fa_state[0];
        vec4 old1 = fa_state[1];
        if (!FA_Finite1(old0.x) || !FA_Finite1(old0.y)
                || !FA_Finite1(old0.z) || !FA_Finite1(old0.w)
                || !FA_Finite1(old1.x) || !FA_Finite1(old1.y)
                || !FA_Finite1(old1.z) || !FA_Finite1(old1.w)) {
            old0 = vec4(0.0, 0.50, 0.0, 0.0);
            old1 = vec4(0.0, 0.0, 0.0, _FA_LOG_MAX);
        }

        float x = old0.x;
        float knee = clamp(old0.y, _FA_KNEE_MIN, _FA_KNEE_MAX);
        float cutTimer = old0.z;
        float cutBoost = old0.w;
        bool initialized = old1.x > 0.5;
        bool cutEvent = false;

        if (haveFrame) {
            cutTimer = (D > _FA_AE_CUT_DIST)
                ? cutTimer + total
                : 0.0;
            if (cutTimer >= _FA_AE_CUT_CONFIRM) {
                cutEvent = true;
                cutTimer = 0.0;
                cutBoost = 1.0;
                fa_update_hist_ref = 1;
            } else {
                cutBoost *= exp(-total / _FA_AE_CUT_BOOST_TAU);
                fa_update_hist_ref = (D <= _FA_AE_CUT_DIST) ? 1 : 0;
            }
        }

        float pTopSmooth = clamp(
            old1.w, _FA_LOG_MIN, _FA_LOG_MAX);
        if (haveFrame && !initialized) {
            pTopSmooth = pTop;
        } else if (haveFrame) {
            float topTau = cutEvent
                ? _FA_AE_TOP_TAU_CUT
                : _FA_AE_TOP_TAU;
            pTopSmooth += (pTop - pTopSmooth)
                * (1.0 - exp(-total / topTau));
        }

        float brightFraction = histSamples > 0u
            ? clamp(float(histBright) / float(histSamples), 0.0, 1.0)
            : 0.0;
        float clipF = 1.0 - smoothstep(
            _FA_AE_CLIP_LO, _FA_AE_CLIP_HI, brightFraction);
        float eGrey = (OutputEncoding == FA_SRGB)
            ? _FA_EGREY_SRGB
            : _FA_EGREY_GAMMA22;
        float darkGate = smoothstep(
            _FA_AE_DARK_GATE_LO, _FA_AE_DARK_GATE_HI, pMid);
        float keyBias =
            -_FA_AE_KEY_DARK_BIAS
                * (1.0 - smoothstep(
                    _FA_AE_KEY_DARK_LO, _FA_AE_KEY_DARK_HI, pMid))
            -_FA_AE_KEY_BRIGHT_BIAS
                * smoothstep(
                    _FA_AE_KEY_BRIGHT_LO, _FA_AE_KEY_BRIGHT_HI, pMid);
        float targetEV = eGrey - pMid + keyBias;
        if (targetEV < 0.0)
            targetEV *= clipF;
        float predictedTop = pTopSmooth + targetEV;
        targetEV -= _FA_AE_TOP_PULL
            * max(predictedTop
                  - (_FA_LOG_MAX - _FA_AE_TOP_HEADROOM), 0.0);
        if (targetEV > 0.0)
            targetEV *= darkGate;
        targetEV = clamp(targetEV, -_FA_AE_EV_LIMIT, _FA_AE_EV_LIMIT);
        if (!FA_Finite1(targetEV))
            targetEV = 0.0;

        float eHi = pHigh + clamp(
            pTopSmooth - pHigh, 0.0, _FA_KNEE_TAIL_MAX_EV);
        float kneeRaw = mix(
            _FA_KNEE_MIN, _FA_KNEE_MAX,
            clamp((eHi - _FA_KNEE_E90_LO)
                / (_FA_KNEE_E90_HI - _FA_KNEE_E90_LO), 0.0, 1.0));

        if (haveFrame && !initialized) {
            x = targetEV;
            knee = kneeRaw;
            initialized = true;
        } else if (haveFrame) {
            if (cutEvent) {
                float snapCap = _FA_AE_RATE_CUT * total;
                x += clamp((targetEV - x) * _FA_AE_CUT_SNAP,
                           -snapCap, snapCap);
            }

            float rateCap = mix(
                _FA_AE_RATE, _FA_AE_RATE_CUT,
                clamp(cutBoost, 0.0, 1.0));
            int steps = max(1, int(ceil(total / 0.0333)));
            float dt = total / float(steps);
            for (int st = 0; st < steps; ++st) {
                float err = targetEV - x;
                if (abs(err) > _FA_AE_DEADBAND) {
                    float tau = (targetEV < x)
                        ? _FA_AE_TAU_BRIGHT
                        : _FA_AE_TAU_DARK;
                    float xPrev = x;
                    x += err * (1.0 - exp(-dt / tau));
                    float maxStep = rateCap * dt;
                    x = clamp(x, xPrev - maxStep, xPrev + maxStep);
                }
            }
            if (AutoHighlightKnee != 0)
                knee += (kneeRaw - knee)
                    * (1.0 - exp(-total / _FA_AE_KNEE_TAU));
        }

        if (!FA_Finite1(x))
            x = targetEV;

        fa_state[0] = vec4(x, knee, cutTimer, cutBoost);
        fa_state[1] = vec4(initialized ? 1.0 : 0.0,
                           pMid, clipF, pTopSmooth);
        fa_state[2] = vec4(
            D, clamp(cutBoost, 0.0, 1.0),
            total, stalled ? 1.0 : 0.0);
        fa_last_pts = PTS;

        float gainEV = clamp(x, -_FA_AE_EV_LIMIT, _FA_AE_EV_LIMIT)
            + clamp(BrightnessOffset, -_FA_GAIN_LIMIT, _FA_GAIN_LIMIT);
        gainEV = min(gainEV, _FA_LOG_MAX);
        float buildKnee = (AutoHighlightKnee != 0)
            ? clamp(knee, _FA_KNEE_MIN, _FA_KNEE_MAX)
            : HighlightKnee;

        fa_state_gain = exp2(gainEV);
        fa_state_join = FA_ChooseKneeJoin(fa_state_gain, buildKnee);

        vec3 wbBaseGain = FA_ColorTempGain();
        if (AutoWhiteBalance != 0)
            wbBaseGain = vec3(1.0);
        fa_wb = vec4(wbBaseGain, 0.0);
    }
    barrier();

    fa_hist_smooth[lane] = fa_smooth_shared[lane];
    if (fa_update_hist_ref != 0 && fa_total > 0u) {
        float fresh = float(fa_hist_shared[lane]) * invT;
        fa_hist_ref[lane] = fresh;
    }

    for (uint i = lane; i < uint(_FA_LUT_SIZE); i += 256u) {
        float u = _FA_LUT_DOMAIN
            * float(i) / float(_FA_LUT_SIZE - 1);
        fa_lut_native[i] = FA_Dn(fa_state_gain * u);
    }
    barrier();

    for (int attempt = 0; attempt < 4; ++attempt) {
        float buildY0;
        float buildM0;
        FA_ShoulderTangents(
            fa_state_gain, fa_state_join, buildY0, buildM0);
        FA_FillLutShared(
            lane, fa_state_gain, fa_state_join, buildY0, buildM0);
        barrier();
        if (lane == 0u) {
            fa_state_fail = FA_ValidateLut() ? 0 : 1;
            if (fa_state_fail != 0 && attempt < 3) {
                fa_state_join = FA_ResolveKneeJoin(
                    max(_FA_U_B * 1.25, fa_state_join - 0.025),
                    fa_state_gain);
            }
        }
        barrier();
        if (fa_state_fail == 0)
            break;
    }

    for (int tier = 0; tier < 4 && fa_state_fail != 0; ++tier) {
        if (lane == 0u)
            fa_state_join = 0.85 - 0.20 * float(tier);
        barrier();
        float flatY0 = FA_BaseCurve(fa_state_join, fa_state_gain);
        FA_FillLutShared(
            lane, fa_state_gain, fa_state_join, flatY0, 0.0);
        barrier();
        if (lane == 0u)
            fa_state_fail = FA_ValidateLut() ? 0 : 1;
        barrier();
    }

    if (fa_state_fail != 0) {
        if (lane == 0u)
            fa_state_join = 1.0;
        barrier();
        for (uint i = lane; i < uint(_FA_LUT_SIZE); i += 256u)
            fa_lut_shared[i] = clamp(fa_lut_native[i], 0.0, 1.0);
        barrier();
        if (lane == 0u)
            fa_state_fail = FA_ValidateLut() ? 0 : 1;
        barrier();
    }

    if (fa_state_fail != 0) {
        if (lane == 0u)
            fa_state_join = 1.0;
        barrier();
        for (uint i = lane; i < uint(_FA_LUT_SIZE); i += 256u)
            fa_lut_shared[i] = float(i) / float(_FA_LUT_SIZE - 1);
        barrier();
        if (lane == 0u)
            fa_state_fail = FA_ValidateLut() ? 0 : 1;
        barrier();
    }

    for (uint i = lane; i < uint(_FA_LUT_SIZE); i += 256u)
        fa_lut[i] = fa_lut_shared[i];

    barrier();
    imageStore(
        out_image, ivec2(gl_GlobalInvocationID.xy),
        vec4(fa_state_gain, fa_state_join, float(fa_state_fail), 1.0));
}

//!HOOK OUTPUT
//!BIND FA_STATE
//!BIND FA_AWB_GROUPS
//!BIND HOOKED
//!SAVE FA_AWB_PASS
//!DESC [FlexAgX_RT] (v2.0) fuse automatic white balance
//!WIDTH 256
//!HEIGHT 1
//!COMPUTE 256 1 256 1

#define _FA_AWB_MAX_GROUPS (16384)
#define _FA_AWB_GAIN_LIMIT_LOG (0.3364722366212129)
#define _FA_AWB_GAIN_LIMIT_HI (0.5306282510621704)
#define _FA_AWB_CUR_TAU (1.0)
#define _FA_AWB_CUT_TAU (0.45)
#define _FA_AWB_MAX_RATE (0.18)
#define _FA_AWB_CUT_RATE (0.45)
#define _FA_AWB_TARGET_TAU (0.50)
#define _FA_AWB_TARGET_RATE (0.30)
#define _FA_AWB_CUT_BOOST_TAU (0.70)
#define _FA_AWB_DEADBAND (0.004)
#define _FA_AWB_CONF_TAU (0.35)
#define _FA_AWB_HOLD_SECONDS (8.0)
#define _FA_AWB_RELAX_RATE (0.03)
#define _FA_AWB_AGREEMENT_SIGMA (0.15)
#define _FA_AWB_E2_MIN (6.0)
#define _FA_AWB_E2_FULL (48.0)
#define _FA_AWB_E3_MIN (10.0)
#define _FA_AWB_E3_FULL (64.0)
#define _FA_AWB_SPREAD_MIN (0.01)
#define _FA_AWB_PLAUS_CHROMA_LO (0.50)
#define _FA_AWB_PLAUS_CHROMA_HI (1.10)
#define _FA_AWB_SOLO_DISCOUNT (0.85)
#define _FA_AWB_CUT_CHROMA (0.06)

const vec3 FA_LUMA = vec3(0.2126, 0.7152, 0.0722);

shared vec4 fa_awb_reduction[256];
shared vec3 fa_awb_mu;
shared vec3 fa_awb_mu_init;
shared float fa_awb_mu_w0;

bool FA_Finite1(float v) {
    return v > -1.0e30 && v < 1.0e30;
}

float FA_SignedCbrt(float c) {
    return sign(c) * pow(abs(c), 1.0 / 3.0);
}

vec3 FA_OklabFromLinear(vec3 rgb) {
    vec3 lms = vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
    vec3 lmsP = vec3(
        FA_SignedCbrt(lms.x),
        FA_SignedCbrt(lms.y),
        FA_SignedCbrt(lms.z));
    return vec3(
        dot(vec3(0.2104542553, 0.7936177850, -0.0040720468), lmsP),
        dot(vec3(1.9779984951, -2.4285922050, 0.4505937099), lmsP),
        dot(vec3(0.0259040371, 0.7827717662, -0.8086757660), lmsP));
}

vec3 FA_LinearFromOklab(vec3 lab) {
    float L = lab.x;
    float a = lab.y;
    float b = lab.z;
    float lp = L + 0.3963377774 * a + 0.2158037573 * b;
    float mp = L - 0.1055613458 * a - 0.0638541728 * b;
    float sp = L - 0.0894841775 * a - 1.2914855480 * b;
    float l = lp * lp * lp;
    float m = mp * mp * mp;
    float s = sp * sp * sp;
    return vec3(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

vec3 FA_TempWhiteRGB(float tempK) {
    float u = 1000.0 / tempK;
    float u2 = u * u;
    float u3 = u2 * u;
    float x = (tempK < 4000.0)
        ? -0.2661239 * u3 - 0.2343580 * u2 + 0.8776956 * u + 0.179910
        : -3.0258469 * u3 + 2.1070379 * u2 + 0.2226347 * u + 0.240390;
    float x2 = x * x;
    float x3 = x2 * x;
    float y;
    if (tempK < 2222.0)
        y = -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683;
    else if (tempK < 4000.0)
        y = -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867;
    else
        y = 3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483;

    float invY = 1.0 / max(y, 1.0e-4);
    float X = x * invY;
    float Z = (1.0 - x - y) * invY;
    vec3 w = vec3(
         3.2406255 * X - 1.5372080 - 0.4986286 * Z,
        -0.9689307 * X + 1.8757561 + 0.0415175 * Z,
         0.0557101 * X - 0.2040211 + 1.0569959 * Z);
    w = max(w, vec3(0.0));
    return w / max(dot(w, FA_LUMA), 1.0e-6);
}

vec3 FA_RGBToLMS(vec3 rgb) {
    return vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
}

vec3 FA_AwbNormLuma(vec3 e) {
    return e / max(dot(e, FA_LUMA), 1.0e-6);
}

float FA_AwbPlausibility(vec3 e) {
    float agg = clamp(AWBAggressiveness, 0.0, 1.0);
    float X = dot(e, vec3(0.4124564, 0.3575761, 0.1804375));
    float Y = max(dot(e, FA_LUMA), 1.0e-6);
    float Z = dot(e, vec3(0.0193339, 0.1191920, 0.9503041));
    float sum = max(X + Y + Z, 1.0e-6);
    float x = X / sum;
    float y = Y / sum;
    float denom = 0.1858 - y;
    denom = (abs(denom) < 1.0e-4)
        ? ((denom < 0.0) ? -1.0e-4 : 1.0e-4)
        : denom;
    float n = (x - 0.3320) / denom;
    float cct = 449.0 * n * n * n
              + 3525.0 * n * n
              + 6823.3 * n
              + 5520.33;
    float cctFloor = mix(0.35, 0.75, agg);
    float cctPlaus = (cct > 1667.0 && cct < 25000.0)
        ? cctFloor
            + (1.0 - cctFloor)
              * smoothstep(2000.0, 3400.0, cct)
              * (1.0 - smoothstep(14000.0, 26000.0, cct))
        : 0.0;

    float duvPlaus = 0.0;
    if (cct > 1667.0 && cct < 25000.0) {
        float lu = 1000.0 / cct;
        float lu2 = lu * lu;
        float lu3 = lu2 * lu;
        float lx = (cct < 4000.0)
            ? -0.2661239 * lu3 - 0.2343580 * lu2
              + 0.8776956 * lu + 0.179910
            : -3.0258469 * lu3 + 2.1070379 * lu2
              + 0.2226347 * lu + 0.240390;
        float ly;
        if (cct < 2222.0)
            ly = -1.1063814 * lx * lx * lx
                 - 1.34811020 * lx * lx
                 + 2.18555832 * lx - 0.20219683;
        else if (cct < 4000.0)
            ly = -0.9549476 * lx * lx * lx
                 - 1.37418593 * lx * lx
                 + 2.09137015 * lx - 0.16748867;
        else
            ly = 3.0817580 * lx * lx * lx
                 - 5.87338670 * lx * lx
                 + 3.75112997 * lx - 0.37001483;
        float duv = length(vec2(x - lx, y - ly));
        float duvLo = mix(0.008, 0.026, agg);
        float duvHi = mix(0.03, 0.08, agg);
        duvPlaus = 1.0 - smoothstep(duvLo, duvHi, duv);
    }

    vec3 logE = log(max(e, vec3(1.0e-6)));
    float chroma = length(logE - dot(logE, FA_LUMA));
    float chromaPenalty = 0.75 - 0.45 * agg;
    float chromaLo = mix(_FA_AWB_PLAUS_CHROMA_LO, 0.95, agg);
    float chromaHi = mix(_FA_AWB_PLAUS_CHROMA_HI, 1.90, agg);
    float chromaPlaus = 1.0 - chromaPenalty
        * smoothstep(chromaLo, chromaHi, chroma);
    return clamp(cctPlaus * chromaPlaus * duvPlaus, 0.0, 1.0);
}

vec3 FA_AwbCorrectionLog(vec3 e, vec3 refWhite) {
    vec3 corr = refWhite / max(e, vec3(1.0e-4));
    corr /= max(dot(corr, FA_LUMA), 1.0e-6);
    vec3 l = log(max(corr, vec3(1.0e-6)));
    l -= dot(l, FA_LUMA);
    return l;
}

void FA_Reduce(out vec4 result) {
    uint lane = gl_LocalInvocationID.x;
    barrier();
    for (uint step = 128u; step > 0u; step >>= 1u) {
        if (lane < step)
            fa_awb_reduction[lane] += fa_awb_reduction[lane + step];
        barrier();
    }
    result = fa_awb_reduction[0];
}

void hook() {
    uint lane = gl_LocalInvocationID.x;

    if (OverallStrength <= 0.0 || AutoWhiteBalance == 0) {
        if (lane < 4u)
            fa_awb_state[lane] = vec4(0.0);
        imageStore(
            out_image, ivec2(gl_GlobalInvocationID.xy), vec4(0.0));
        return;
    }

    uint groupX = (uint(HOOKED_size.x) + 127u) / 128u;
    uint groupY = (uint(HOOKED_size.y) + 127u) / 128u;
    uint groupCount = min(
        groupX * groupY, uint(_FA_AWB_MAX_GROUPS));

    vec4 local0 = vec4(0.0);
    vec4 local1 = vec4(0.0);
    vec4 local2 = vec4(0.0);
    vec4 local3 = vec4(0.0);
    vec4 local4 = vec4(0.0);
    for (uint g = lane; g < groupCount; g += 256u) {
        uint base = g * 5u;
        local0 += fa_awb_groups[base + 0u];
        local1 += fa_awb_groups[base + 1u];
        local2 += fa_awb_groups[base + 2u];
        local3 += fa_awb_groups[base + 3u];
        local4 += fa_awb_groups[base + 4u];
    }

    vec4 A0 = vec4(0.0);
    vec4 A1 = vec4(0.0);
    vec4 A2 = vec4(0.0);
    vec4 A3 = vec4(0.0);
    vec4 A4 = vec4(0.0);

    fa_awb_reduction[lane] = local0;
    FA_Reduce(A0);
    fa_awb_reduction[lane] = local1;
    FA_Reduce(A1);
    fa_awb_reduction[lane] = local2;
    FA_Reduce(A2);
    fa_awb_reduction[lane] = local3;
    FA_Reduce(A3);
    fa_awb_reduction[lane] = local4;
    FA_Reduce(A4);

    if (lane == 0u) {
        fa_awb_mu = (A0.x > 1.0e-6)
            ? FA_AwbNormLuma(pow(
                max(A0.yzw / A0.x, vec3(0.0)), vec3(1.0 / 3.0)))
            : vec3(1.0);
        fa_awb_mu_init = fa_awb_mu;
        fa_awb_mu_w0 = A0.x;
    }
    barrier();

    for (int irls = 0; irls < 2; ++irls) {
        vec3 sumWeightedE = vec3(0.0);
        float sumW = 0.0;
        for (uint g = lane; g < groupCount; g += 256u) {
            vec4 groupValue = fa_awb_groups[g * 5u];
            if (groupValue.x > 1.0e-6) {
                vec3 estimate = FA_AwbNormLuma(pow(
                    max(groupValue.yzw / groupValue.x, vec3(0.0)),
                    vec3(1.0 / 3.0)));
                vec3 deviation = estimate - fa_awb_mu;
                float weight = groupValue.x
                    / (1.0 + dot(deviation, deviation) * 44.444);
                sumWeightedE += weight * estimate;
                sumW += weight;
            }
        }
        fa_awb_reduction[lane] = vec4(sumWeightedE, sumW);
        barrier();
        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lane < step)
                fa_awb_reduction[lane] += fa_awb_reduction[lane + step];
            barrier();
        }
        if (lane == 0u) {
            fa_awb_mu = (
                fa_awb_reduction[0].w > 1.0e-6
                && fa_awb_reduction[0].w > 0.05 * fa_awb_mu_w0)
                ? FA_AwbNormLuma(
                    fa_awb_reduction[0].xyz
                    / fa_awb_reduction[0].w)
                : fa_awb_mu_init;
        }
        barrier();
    }

    if (lane == 0u) {
        float aggressiveness = clamp(AWBAggressiveness, 0.0, 1.0);
        float Nw = A0.x;
        float sampledWeight = A4.w;
        float validFraction = Nw / max(sampledWeight, 1.0e-6);
        bool haveScene = Nw >= 64.0
            && (validFraction >= 0.05
                || (Nw >= 1024.0 && validFraction >= 0.01));

        float meanY = A4.y / max(Nw, 1.0e-6);
        float meanRn = A3.y / max(Nw, 1.0e-6);
        float meanBn = A3.w / max(Nw, 1.0e-6);
        float varRn = max(
            A3.z / max(Nw, 1.0e-6)
            - (meanRn - 1.0 / 3.0) * (meanRn - 1.0 / 3.0),
            0.0);
        float varBn = max(
            A4.x / max(Nw, 1.0e-6)
            - (meanBn - 1.0 / 3.0) * (meanBn - 1.0 / 3.0),
            0.0);
        float stdC = sqrt(varRn + varBn);
        float meanChroma = length(vec2(
            meanRn - 1.0 / 3.0, meanBn - 1.0 / 3.0));
        float chromaRatio = meanChroma / max(stdC, 0.01);
        float uniformCast =
            smoothstep(0.02, 0.05, meanChroma)
            * (1.0 - smoothstep(0.02, 0.045, stdC));
        float dominancePenalty = mix(
            1.0 - 0.65 * smoothstep(2.0, 4.0, chromaRatio),
            1.0, uniformCast);
        float bimodalPenalty = mix(
            0.35, 1.0, clamp(chromaRatio / 0.6, 0.0, 1.0));
        float countTerm =
            smoothstep(64.0, 256.0, Nw)
            * max(
                smoothstep(0.10, 0.35, validFraction),
                smoothstep(0.005, 0.02, validFraction)
                * smoothstep(1024.0, 4096.0, Nw));
        float exposureTerm =
            smoothstep(0.004, 0.02, meanY)
            * (1.0 - smoothstep(0.65, 0.92, meanY));
        float edgePresence = smoothstep(16.0, 64.0, A2.w);
        float diversityTerm =
            smoothstep(0.008, 0.045, stdC) * edgePresence;

        vec4 s0 = fa_awb_state[0];
        vec4 s1 = fa_awb_state[1];
        vec4 s2 = fa_awb_state[2];
        vec4 s3 = fa_awb_state[3];
        if (!FA_Finite1(s0.x) || !FA_Finite1(s0.y)
                || !FA_Finite1(s0.z) || !FA_Finite1(s0.w)
                || !FA_Finite1(s1.x) || !FA_Finite1(s1.y)
                || !FA_Finite1(s1.z) || !FA_Finite1(s1.w)
                || !FA_Finite1(s2.x) || !FA_Finite1(s2.y)
                || !FA_Finite1(s2.z)
                || !FA_Finite1(s3.x) || !FA_Finite1(s3.z)
                || abs(s2.w - 1.0) > 0.01) {
            s0 = vec4(0.0);
            s1 = vec4(0.0);
            s2 = vec4(0.0);
            s3 = vec4(0.0);
        }

        float meanYPrev = s1.y;
        float meanRnPrev = s1.z;
        float meanBnPrev = s1.w;
        vec3 current = s0.xyz;
        float confidenceSmooth = s0.w;
        float holdTimer = s1.x;
        vec3 target = s2.xyz;
        float recentCutPrev = s3.x;

        vec3 e1 = fa_awb_mu;
        float castPresence =
            smoothstep(0.015, 0.045, meanChroma)
            * smoothstep(0.35, 0.80, chromaRatio);
        float aggressivenessFloor =
            aggressiveness * aggressiveness
            * max(uniformCast, castPresence)
            * countTerm;
        float conf1 = 0.0;
        if (max(A0.y, max(A0.z, A0.w)) > 0.0) {
            conf1 = FA_AwbPlausibility(e1) * countTerm
                * exposureTerm
                * mix(0.15, 1.0, max(diversityTerm, uniformCast));
            conf1 = max(
                conf1, aggressivenessFloor * exposureTerm);
        }

        vec3 e2 = FA_AwbNormLuma(
            A1.xyz / max(A1.w, 1.0e-4));
        float conf2 = FA_AwbPlausibility(e2)
            * smoothstep(0.006, 0.04, A1.w / max(Nw, 1.0e-6))
            * smoothstep(_FA_AWB_E2_MIN, _FA_AWB_E2_FULL, A1.w);
        float flashRatio = meanY / max(meanYPrev, 0.02);
        conf2 *= 1.0 - 0.85 * smoothstep(2.0, 6.0, flashRatio);
        conf2 = max(
            conf2,
            aggressivenessFloor
            * smoothstep(0.006, 0.04, A1.w / max(Nw, 1.0e-6))
            * smoothstep(_FA_AWB_E2_MIN, _FA_AWB_E2_FULL, A1.w));

        vec3 e3raw = A2.xyz / max(A2.w, 1.0e-4);
        float meanEdge = A3.x / max(A2.w, 1.0e-4);
        float meanAbsD = A4.z / max(A2.w, 1.0e-4);
        float consistency = length(e3raw) / max(meanAbsD, 1.0e-4);
        vec3 e3 = FA_AwbNormLuma(e3raw);
        float conf3 = FA_AwbPlausibility(e3)
            * smoothstep(0.005, 0.04, A2.w / max(Nw, 1.0e-6))
            * smoothstep(_FA_AWB_E3_MIN, _FA_AWB_E3_FULL, A2.w)
            * smoothstep(0.002, 0.015, meanEdge)
            * (1.0 - smoothstep(0.8, 1.6, meanEdge))
            * exposureTerm
            * smoothstep(0.15, 0.45, consistency);
        conf3 = max(
            conf3,
            aggressivenessFloor
            * smoothstep(_FA_AWB_E3_MIN, _FA_AWB_E3_FULL, A2.w)
            * exposureTerm);

        vec3 fused = vec3(0.0);
        float fusedConf = 0.0;
        float agreement = 1.0;
        float totalBase = conf1 + conf2 + conf3;
        if (totalBase > 1.0e-4) {
            vec3 d65 = FA_TempWhiteRGB(6500.0);
            vec3 c1 = FA_AwbCorrectionLog(e1, d65);
            vec3 c2 = FA_AwbCorrectionLog(e2, d65);
            vec3 c3 = FA_AwbCorrectionLog(e3, d65);
            fused = (conf1 * c1 + conf2 * c2 + conf3 * c3)
                / totalBase;
            fused = clamp(
                fused,
                vec3(-_FA_AWB_GAIN_LIMIT_HI),
                vec3(_FA_AWB_GAIN_LIMIT_HI));

            float sigma2 = _FA_AWB_AGREEMENT_SIGMA
                         * _FA_AWB_AGREEMENT_SIGMA;
            float devCap = 4.0 * sigma2;
            float d1 = min(dot(c1 - fused, c1 - fused), devCap);
            float d2 = min(dot(c2 - fused, c2 - fused), devCap);
            float d3 = min(dot(c3 - fused, c3 - fused), devCap);
            float spreadW =
                (conf1 * d1 + conf2 * d2 + conf3 * d3)
                / totalBase;
            float spreadU = 0.0;
            float weightU = 0.0;
            float validEstimators = 0.0;
            if (conf1 > _FA_AWB_SPREAD_MIN) {
                spreadU += conf1 * d1;
                weightU += conf1;
                validEstimators += 1.0;
            }
            if (conf2 > _FA_AWB_SPREAD_MIN) {
                spreadU += conf2 * d2;
                weightU += conf2;
                validEstimators += 1.0;
            }
            if (conf3 > _FA_AWB_SPREAD_MIN) {
                spreadU += conf3 * d3;
                weightU += conf3;
                validEstimators += 1.0;
            }
            spreadU = weightU > 1.0e-6
                ? spreadU / weightU
                : 0.0;
            float spread = max(spreadW, 0.5 * spreadU);
            agreement = exp(-spread / sigma2);

            float plausFused = FA_AwbPlausibility(
                FA_AwbNormLuma(exp(-fused)));
            float flatGate = max(
                smoothstep(0.003, 0.02, stdC), uniformCast);
            fusedConf = clamp(totalBase * 0.8, 0.0, 1.0)
                * agreement
                * plausFused
                * flatGate
                * dominancePenalty
                * bimodalPenalty;
            fusedConf *= mix(
                _FA_AWB_SOLO_DISCOUNT, 1.0,
                clamp((validEstimators - 1.0) / 2.0, 0.0, 1.0));
            fusedConf = max(
                fusedConf,
                aggressivenessFloor * agreement * flatGate);
        }

        if (!FA_Finite1(fused.x) || !FA_Finite1(fused.y)
                || !FA_Finite1(fused.z) || !FA_Finite1(fusedConf)) {
            fused = vec3(0.0);
            fusedConf = 0.0;
        }

        float total = clamp(fa_state[2].z, 0.0, 0.5);
        bool stalled = fa_state[2].w > 0.5;
        int steps = max(1, int(ceil(total / 0.0333)));
        float stepDt = total / float(steps);
        float gainLimit = mix(
            _FA_AWB_GAIN_LIMIT_LOG,
            _FA_AWB_GAIN_LIMIT_HI,
            aggressiveness * aggressiveness);
        vec3 estimate = clamp(
            fused * aggressiveness,
            vec3(-gainLimit), vec3(gainLimit));
        bool evidence = haveScene && fusedConf > 0.10;

        if (!stalled) {
            float histD = fa_state[2].x;
            if (!FA_Finite1(histD) || histD < 0.0 || histD > 4.0)
                histD = 0.0;
            bool hadTarget = s2.w > 0.5;
            bool previousScene = s3.w > 0.5;
            bool sceneCut = false;
            if (haveScene && hadTarget) {
                if (!previousScene) {
                    sceneCut = true;
                } else {
                    float lumaJump = abs(meanY - meanYPrev)
                        / max(max(meanY, meanYPrev), 0.02);
                    float chromaJump =
                        abs(meanRn - meanRnPrev)
                        + abs(meanBn - meanBnPrev);
                    sceneCut = chromaJump > _FA_AWB_CUT_CHROMA
                        || (lumaJump > 0.40 && histD > 0.30)
                        || histD > 0.60;
                }
            }

            float recentCut = sceneCut
                ? 1.0
                : recentCutPrev
                  * exp(-total / _FA_AWB_CUT_BOOST_TAU);
            confidenceSmooth += (fusedConf - confidenceSmooth)
                * (1.0 - exp(-total / _FA_AWB_CONF_TAU));
            confidenceSmooth = clamp(
                confidenceSmooth, 0.0, 1.0);
            if (sceneCut && fusedConf > confidenceSmooth)
                confidenceSmooth = fusedConf;

            if (evidence) {
                holdTimer = 0.0;
                vec3 error = estimate - target;
                float errorMax = max(
                    abs(error.r), max(abs(error.g), abs(error.b)));
                if (errorMax > _FA_AWB_DEADBAND) {
                    float trust = clamp(
                        agreement, 0.0, 1.0)
                        * clamp(confidenceSmooth, 0.0, 1.0);
                    float k = (1.0 - exp(-total / _FA_AWB_TARGET_TAU))
                        * trust;
                    float targetCap = _FA_AWB_TARGET_RATE
                        * total
                        * (1.0 + 3.0 * recentCut);
                    target += clamp(
                        error * k, vec3(-targetCap), vec3(targetCap));
                }
            } else {
                holdTimer = min(holdTimer + total, 1.0e6);
                if (holdTimer > _FA_AWB_HOLD_SECONDS)
                    target *= exp(-total * _FA_AWB_RELAX_RATE);
            }

            target -= dot(target, FA_LUMA);
            target = clamp(
                target, vec3(-gainLimit), vec3(gainLimit));
            target -= dot(target, FA_LUMA);
            target = clamp(
                target, vec3(-gainLimit), vec3(gainLimit));

            float tau = mix(
                _FA_AWB_CUR_TAU, _FA_AWB_CUT_TAU, recentCut);
            float rateCap = mix(
                _FA_AWB_MAX_RATE, _FA_AWB_CUT_RATE, recentCut);
            for (int st = 0; st < steps; ++st) {
                vec3 delta = target - current;
                float stepCap = rateCap * stepDt;
                current += clamp(
                    delta * (stepDt / max(tau, stepDt)),
                    vec3(-stepCap), vec3(stepCap));
                current -= dot(current, FA_LUMA);
            }
            current = clamp(
                current, vec3(-gainLimit), vec3(gainLimit));
            current -= dot(current, FA_LUMA);
            current = clamp(
                current, vec3(-gainLimit), vec3(gainLimit));

            if (!FA_Finite1(current.x)
                    || !FA_Finite1(current.y)
                    || !FA_Finite1(current.z))
                current = vec3(0.0);
            if (!FA_Finite1(confidenceSmooth))
                confidenceSmooth = 0.0;
            if (!FA_Finite1(holdTimer) || holdTimer < 0.0)
                holdTimer = _FA_AWB_HOLD_SECONDS;
            if (!FA_Finite1(target.x)
                    || !FA_Finite1(target.y)
                    || !FA_Finite1(target.z))
                target = current;

            fa_awb_state[0] = vec4(current, confidenceSmooth);
            fa_awb_state[1] = vec4(
                holdTimer,
                haveScene ? meanY : meanYPrev,
                haveScene ? meanRn : meanRnPrev,
                haveScene ? meanBn : meanBnPrev);
            fa_awb_state[2] = vec4(target, 1.0);
            fa_awb_state[3] = vec4(
                recentCut,
                evidence ? 1.0 : 0.0,
                agreement,
                haveScene ? 1.0 : 0.0);
        }

        if (!FA_Finite1(confidenceSmooth))
            confidenceSmooth = 0.0;
        vec3 applied = clamp(
            current, vec3(-gainLimit), vec3(gainLimit));
        vec3 d65White = FA_TempWhiteRGB(6500.0);
        vec3 illuminant = FA_AwbNormLuma(
            d65White * exp(-applied));
        vec3 lmsEstimate = FA_RGBToLMS(illuminant);
        vec3 lmsNeutral = FA_RGBToLMS(d65White);
        vec3 awbGain = clamp(
            lmsNeutral / max(lmsEstimate, vec3(1.0e-4)),
            vec3(0.5), vec3(2.0));
        fa_wb = vec4(awbGain, 0.0);
        imageStore(
            out_image, ivec2(gl_GlobalInvocationID.xy),
            vec4(awbGain, float(evidence)));
    } else {
        imageStore(
            out_image, ivec2(gl_GlobalInvocationID.xy),
            vec4(0.0));
    }
}

//!HOOK OUTPUT
//!BIND HOOKED
//!BIND FA_STATE
//!SAVE FA_TONED
//!DESC [FlexAgX_RT] (v2.0) apply tone curve and hue restoration
//!COMPUTE 8 8

#define _FA_LUT_SIZE (1024)
#define _FA_LUT_DOMAIN (1.0)
#define _FA_EPS_LUMA (1.0e-4)
#define _FA_EPS_RATIO (1.0e-6)
#define _FA_TWO_PI (6.28318530717958647692)
#define _FA_PI (3.14159265358979323846)

float FA_SRGBDecode1(float c) {
    c = max(c, 0.0);
    return (c <= 0.04045) ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

float FA_GammaDecode1(float c) {
    return pow(max(c, 0.0), 2.2);
}

float FA_InputDecode1(float c) {
    return (InputEncoding == FA_SRGB) ? FA_SRGBDecode1(c) : FA_GammaDecode1(c);
}

vec3 FA_Decode(vec3 c) {
    return vec3(FA_InputDecode1(c.r), FA_InputDecode1(c.g), FA_InputDecode1(c.b));
}

float FA_SignedCbrt(float c) {
    return sign(c) * pow(abs(c), 1.0 / 3.0);
}

vec3 FA_OklabFromLinear(vec3 rgb) {
    vec3 lms = vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
    vec3 lmsP = vec3(
        FA_SignedCbrt(lms.x),
        FA_SignedCbrt(lms.y),
        FA_SignedCbrt(lms.z));
    return vec3(
        dot(vec3(0.2104542553, 0.7936177850, -0.0040720468), lmsP),
        dot(vec3(1.9779984951, -2.4285922050, 0.4505937099), lmsP),
        dot(vec3(0.0259040371, 0.7827717662, -0.8086757660), lmsP));
}

vec3 FA_LinearFromOklab(vec3 lab) {
    float L = lab.x;
    float a = lab.y;
    float b = lab.z;
    float lp = L + 0.3963377774 * a + 0.2158037573 * b;
    float mp = L - 0.1055613458 * a - 0.0638541728 * b;
    float sp = L - 0.0894841775 * a - 1.2914855480 * b;
    float l = lp * lp * lp;
    float m = mp * mp * mp;
    float s = sp * sp * sp;
    return vec3(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

vec3 FA_Inset(vec3 rgb) {
    return vec3(
        dot(vec3(0.842479062253094, 0.0423282422610123, 0.0423756549057051), rgb),
        dot(vec3(0.0784335999999992, 0.878468636469772, 0.0784336), rgb),
        dot(vec3(0.0792237451477643, 0.0791661274605434, 0.879142973793104), rgb));
}

vec3 FA_Outset(vec3 rgb) {
    return vec3(
        dot(vec3(1.19687900512017, -0.0528968517574562, -0.0529716355144438), rgb),
        dot(vec3(-0.0980208811401368, 1.15190312990417, -0.0980434501171241), rgb),
        dot(vec3(-0.0990297440797205, -0.0989611768448433, 1.15107367264116), rgb));
}

float FA_WrapAngle(float angle) {
    return angle - _FA_TWO_PI * floor((angle + _FA_PI) / _FA_TWO_PI);
}

float FA_LutFetch(float x) {
    float fi = clamp(x, 0.0, float(_FA_LUT_SIZE - 1));
    int i0 = int(fi);
    int i1 = min(i0 + 1, _FA_LUT_SIZE - 1);
    return mix(fa_lut[i0], fa_lut[i1], fi - float(i0));
}

vec3 FA_WhiteBalance(vec3 rgb, vec3 wbGain) {
    vec3 lms = vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
    lms *= wbGain;
    return vec3(
         4.0767416621 * lms.x
         - 3.3077115913 * lms.y
         + 0.2309699292 * lms.z,
        -1.2684380046 * lms.x
         + 2.6097574011 * lms.y
         - 0.3413193965 * lms.z,
        -0.0041960863 * lms.x
         - 0.7034186147 * lms.y
         + 1.7076147010 * lms.z);
}

void hook() {
    ivec2 pixel = ivec2(gl_GlobalInvocationID.xy);
    if (pixel.x >= int(HOOKED_size.x)
            || pixel.y >= int(HOOKED_size.y))
        return;

    vec4 source = HOOKED_tex(HOOKED_map(pixel));
    if (OverallStrength <= 0.0) {
        imageStore(out_image, pixel, source);
        return;
    }

    vec3 src = max(FA_Decode(source.rgb), vec3(0.0));
    vec3 wbGain = fa_wb.rgb;
    vec3 toneInput = src;

    if (AutoWhiteBalance != 0) {
        vec3 corrected = FA_WhiteBalance(src, wbGain);
        float srcMax = max(src.r, max(src.g, src.b));
        float correctedMax = max(
            corrected.r, max(corrected.g, corrected.b));
        float roll = min(
            1.0 - smoothstep(0.80, 0.97, srcMax),
            1.0 - smoothstep(0.985, 1.10, correctedMax));
        roll = min(
            roll,
            smoothstep(0.0, 0.02, min(src.r, min(src.g, src.b))));
        toneInput = max(
            src + (corrected - src) * roll, vec3(0.0));
    }

    vec3 w = FA_Inset(vec3(1.0));
    vec3 x3 = (FA_Inset(toneInput) / w)
        * (float(_FA_LUT_SIZE - 1) / _FA_LUT_DOMAIN);
    vec3 outValue = vec3(
        FA_LutFetch(x3.r),
        FA_LutFetch(x3.g),
        FA_LutFetch(x3.b));
    vec3 curved = clamp(
        max(FA_Outset(outValue * w), vec3(0.0)),
        vec3(0.0), vec3(1.0));

    vec3 inputLab = FA_OklabFromLinear(toneInput);
    vec3 lab = FA_OklabFromLinear(curved);
    float inputChroma = length(inputLab.yz);
    float inputHue = (inputChroma < _FA_EPS_LUMA)
        ? 0.0
        : atan(inputLab.z, inputLab.y);

    float theta = 0.0;
    vec2 ab = vec2(0.0);
    if (inputChroma >= _FA_EPS_LUMA) {
        float curvedChroma = length(lab.yz);
        float inputRelativeChroma =
            inputChroma / max(inputLab.x, _FA_EPS_LUMA);
        float curvedRelativeChroma =
            curvedChroma / max(lab.x, _FA_EPS_LUMA);
        float saturationRatio =
            curvedRelativeChroma
            / max(inputRelativeChroma, _FA_EPS_LUMA);
        float chromaScale =
            min(1.0, min(saturationRatio, 1.0)
                / max(saturationRatio, _FA_EPS_RATIO));
        lab.yz *= chromaScale;
        curvedChroma *= chromaScale;

        float curvedHue = (curvedChroma < _FA_EPS_LUMA)
            ? 0.0
            : atan(lab.z, lab.y);
        float delta = FA_WrapAngle(inputHue - curvedHue);
        float hueWeight =
            smoothstep(0.0, 0.01, inputChroma)
            * smoothstep(0.002, 0.012, inputRelativeChroma);
        theta = delta
            * (HueRestoration / 100.0)
            * hueWeight;
        ab = lab.yz;
    }

    float cs = cos(theta);
    float sn = sin(theta);
    vec3 restored = FA_LinearFromOklab(vec3(
        lab.x,
        ab.x * cs - ab.y * sn,
        ab.x * sn + ab.y * cs));

    vec3 balanced = restored;
    if (AutoWhiteBalance == 0)
        balanced = FA_WhiteBalance(restored, wbGain);
    imageStore(out_image, pixel, vec4(balanced, source.a));
}

//!HOOK OUTPUT
//!BIND HOOKED
//!BIND FA_TONED
//!DESC [FlexAgX_RT] (v2.0) map gamut and encode output

#define _FA_EPS_RATIO (1.0e-6)
#define _FA_EPS_LUMA (1.0e-4)

const vec3 FA_LUMA = vec3(0.2126, 0.7152, 0.0722);

float FA_SRGBDecode1(float c) {
    c = max(c, 0.0);
    return (c <= 0.04045) ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

float FA_SRGBEncode1(float l) {
    return (l <= 0.0031308) ? 12.92 * l : 1.055 * pow(max(l, 0.0), 1.0 / 2.4) - 0.055;
}

float FA_GammaDecode1(float c) {
    return pow(max(c, 0.0), 2.2);
}

float FA_GammaEncode1(float l) {
    return pow(max(l, 0.0), 1.0 / 2.2);
}

float FA_InputDecode1(float c) {
    return (InputEncoding == FA_SRGB) ? FA_SRGBDecode1(c) : FA_GammaDecode1(c);
}

float FA_OutputEncode1(float l) {
    return (OutputEncoding == FA_SRGB) ? FA_SRGBEncode1(l) : FA_GammaEncode1(l);
}

vec3 FA_Decode(vec3 c) {
    return vec3(FA_InputDecode1(c.r), FA_InputDecode1(c.g), FA_InputDecode1(c.b));
}

vec3 FA_Encode(vec3 c) {
    return vec3(FA_OutputEncode1(c.r), FA_OutputEncode1(c.g), FA_OutputEncode1(c.b));
}

bool FA_Finite1(float v) {
    return v > -1.0e30 && v < 1.0e30;
}

float FA_SignedCbrt(float c) {
    return sign(c) * pow(abs(c), 1.0 / 3.0);
}

vec3 FA_OklabFromLinear(vec3 rgb) {
    vec3 lms = vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
    vec3 lmsP = vec3(
        FA_SignedCbrt(lms.x),
        FA_SignedCbrt(lms.y),
        FA_SignedCbrt(lms.z));
    return vec3(
        dot(vec3(0.2104542553, 0.7936177850, -0.0040720468), lmsP),
        dot(vec3(1.9779984951, -2.4285922050, 0.4505937099), lmsP),
        dot(vec3(0.0259040371, 0.7827717662, -0.8086757660), lmsP));
}

vec3 FA_LinearFromOklab(vec3 lab) {
    float L = lab.x;
    float a = lab.y;
    float b = lab.z;
    float lp = L + 0.3963377774 * a + 0.2158037573 * b;
    float mp = L - 0.1055613458 * a - 0.0638541728 * b;
    float sp = L - 0.0894841775 * a - 1.2914855480 * b;
    float l = lp * lp * lp;
    float m = mp * mp * mp;
    float s = sp * sp * sp;
    return vec3(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

float FA_CompressiveRolloff(float x, float start) {
    if (x <= start)
        return x;
    float endValue = 0.5 * (1.0 + start);
    if (x < 1.0) {
        float t = (x - start) / (1.0 - start);
        return start + (1.0 - start) * (t - 0.5 * t * t);
    }
    float over = x - 1.0;
    return 1.0 - (1.0 - endValue) / (1.0 + 4.0 * over * over);
}

vec3 FA_GamutRowsAt(float u, float kl, float km, float ks) {
    float l_ = 1.0 + u * kl;
    float m_ = 1.0 + u * km;
    float s_ = 1.0 + u * ks;
    float l = l_ * l_ * l_;
    float m = m_ * m_ * m_;
    float s = s_ * s_ * s_;
    return vec3(
         4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
        -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
        -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s);
}

float FA_MinGamutRow(float u, float kl, float km, float ks) {
    vec3 rows = FA_GamutRowsAt(u, kl, km, ks);
    return min(rows.x, min(rows.y, rows.z));
}

float FA_RowDipCandidate(
    float A, float B, float C, float D,
    float uEnd, float bestValue) {
    float endValue = ((A * uEnd + B) * uEnd + C) * uEnd + D;
    if (endValue < -1.0e-6 && uEnd < bestValue)
        bestValue = uEnd;

    float discriminant = B * B - 3.0 * A * C;
    if (abs(A) > 1.0e-9) {
        if (discriminant > 0.0) {
            float root = sqrt(discriminant);
            float u1 = (-B - root) / (3.0 * A);
            float u2 = (-B + root) / (3.0 * A);
            float f1 = ((A * u1 + B) * u1 + C) * u1 + D;
            if (u1 > 0.0 && u1 < uEnd
                    && f1 < -1.0e-6 && u1 < bestValue)
                bestValue = u1;
            float f2 = ((A * u2 + B) * u2 + C) * u2 + D;
            if (u2 > 0.0 && u2 < uEnd
                    && f2 < -1.0e-6 && u2 < bestValue)
                bestValue = u2;
        }
    } else if (abs(B) > 1.0e-9) {
        float u = -C / (2.0 * B);
        float f = ((A * u + B) * u + C) * u + D;
        if (u > 0.0 && u < uEnd && f < -1.0e-6 && u < bestValue)
            bestValue = u;
    }
    return bestValue;
}

float FA_FirstDipLocation(float uEnd, float kl, float km, float ks) {
    float kl2 = kl * kl;
    float km2 = km * km;
    float ks2 = ks * ks;
    float kl3 = kl2 * kl;
    float km3 = km2 * km;
    float ks3 = ks2 * ks;

    float dip = FA_RowDipCandidate(
         4.0767416621 * kl3 - 3.3077115913 * km3 + 0.2309699292 * ks3,
         3.0 * (4.0767416621 * kl2 - 3.3077115913 * km2 + 0.2309699292 * ks2),
         3.0 * (4.0767416621 * kl - 3.3077115913 * km + 0.2309699292 * ks),
         4.0767416621 - 3.3077115913 + 0.2309699292,
         uEnd, 1.0e30);
    dip = FA_RowDipCandidate(
        -1.2684380046 * kl3 + 2.6097574011 * km3 - 0.3413193965 * ks3,
         3.0 * (-1.2684380046 * kl2 + 2.6097574011 * km2 - 0.3413193965 * ks2),
         3.0 * (-1.2684380046 * kl + 2.6097574011 * km - 0.3413193965 * ks),
        -1.2684380046 + 2.6097574011 - 0.3413193965,
         uEnd, dip);
    dip = FA_RowDipCandidate(
        -0.0041960863 * kl3 - 0.7034186147 * km3 + 1.7076147010 * ks3,
         3.0 * (-0.0041960863 * kl2 - 0.7034186147 * km2 + 1.7076147010 * ks2),
         3.0 * (-0.0041960863 * kl - 0.7034186147 * km + 1.7076147010 * ks),
        -0.0041960863 - 0.7034186147 + 1.7076147010,
         uEnd, dip);
    return dip < 1.0e29 ? dip : 0.0;
}

float FA_BisectFirstCrossing(
    float uDip, float kl, float km, float ks) {
    float lo = 0.0;
    float hi = uDip;
    for (int repair = 0; repair < 30; ++repair) {
        float mid = 0.5 * (lo + hi);
        if (FA_MinGamutRow(mid, kl, km, ks) >= 0.0)
            lo = mid;
        else
            hi = mid;
    }
    return lo;
}

float FA_FitHalley(
    float a, float b,
    float k0, float k1, float k2, float k3, float k4,
    float wl, float wm, float ws,
    float kl, float km, float ks) {
    float S = k0 + k1 * a + k2 * b
        + k3 * a * a + k4 * a * b;
    for (int refine = 0; refine < 2; ++refine) {
        float l_ = 1.0 + S * kl;
        float m_ = 1.0 + S * km;
        float s_ = 1.0 + S * ks;
        float l = l_ * l_ * l_;
        float m = m_ * m_ * m_;
        float s = s_ * s_ * s_;
        float ldS = 3.0 * kl * l_ * l_;
        float mdS = 3.0 * km * m_ * m_;
        float sdS = 3.0 * ks * s_ * s_;
        float ldS2 = 6.0 * kl * kl * l_;
        float mdS2 = 6.0 * km * km * m_;
        float sdS2 = 6.0 * ks * ks * s_;
        float F = wl * l + wm * m + ws * s;
        float F1 = wl * ldS + wm * mdS + ws * sdS;
        float F2 = wl * ldS2 + wm * mdS2 + ws * sdS2;
        S -= F * F1 / (F1 * F1 - 0.5 * F * F2);
    }
    return S;
}

bool FA_TryRegion(
    float a, float b, float kl, float km, float ks,
    float k0, float k1, float k2, float k3, float k4,
    float wl, float wm, float ws, int rowIndex,
    out float S) {
    S = FA_FitHalley(
        a, b, k0, k1, k2, k3, k4,
        wl, wm, ws, kl, km, ks);
    if (!FA_Finite1(S) || S <= 0.0 || S >= 4.0)
        return false;

    float uDip = FA_FirstDipLocation(
        S * (1.0 - 1.0e-4), kl, km, ks);
    if (uDip > 0.0) {
        S = FA_BisectFirstCrossing(uDip, kl, km, ks);
        return true;
    }

    vec3 rows = FA_GamutRowsAt(S, kl, km, ks);
    float F = (rowIndex == 0)
        ? rows.x
        : ((rowIndex == 1) ? rows.y : rows.z);
    return abs(F) <= 1.0e-5;
}

float FA_ComputeMaxSaturation(float a, float b) {
    float kl = 0.3963377774 * a + 0.2158037573 * b;
    float km = -0.1055613458 * a - 0.0638541728 * b;
    float ks = -0.0894841775 * a - 1.2914855480 * b;
    float S;
    bool ok;

    if (-1.88170328 * a - 0.80936493 * b > 1.0) {
        ok = FA_TryRegion(
            a, b, kl, km, ks,
            1.19086277, 1.76576728, 0.59662641,
            0.75515197, 0.56771245,
            4.0767416621, -3.3077115913, 0.2309699292,
            0, S);
    } else if (1.81444104 * a - 1.19445276 * b > 1.0) {
        ok = FA_TryRegion(
            a, b, kl, km, ks,
            0.73956515, -0.45954404, 0.08285427,
            0.12541070, 0.14503204,
            -1.2684380046, 2.6097574011, -0.3413193965,
            1, S);
    } else {
        ok = FA_TryRegion(
            a, b, kl, km, ks,
            1.35733652, -0.00915799, -1.15130210,
            -0.50559606, 0.00692167,
            -0.0041960863, -0.7034186147, 1.7076147010,
            2, S);
    }

    if (ok)
        return S;

    float Sa;
    float Sb;
    bool okA = FA_TryRegion(
        a, b, kl, km, ks,
        0.73956515, -0.45954404, 0.08285427,
        0.12541070, 0.14503204,
        -1.2684380046, 2.6097574011, -0.3413193965,
        1, Sa);
    bool okB = FA_TryRegion(
        a, b, kl, km, ks,
        1.35733652, -0.00915799, -1.15130210,
        -0.50559606, 0.00692167,
        -0.0041960863, -0.7034186147, 1.7076147010,
        2, Sb);
    if (okA && okB)
        return min(Sa, Sb);
    if (okA)
        return Sa;
    if (okB)
        return Sb;
    return FA_BisectFirstCrossing(0.85, kl, km, ks);
}

float FA_GamutMaxChroma(float L, float a, float b) {
    float S = clamp(FA_ComputeMaxSaturation(a, b), 0.0, 4.0);
    float kl = 0.3963377774 * a + 0.2158037573 * b;
    float km = -0.1055613458 * a - 0.0638541728 * b;
    float ks = -0.0894841775 * a - 1.2914855480 * b;
    vec3 rgbAtMax = FA_LinearFromOklab(vec3(1.0, S * a, S * b));
    float LCusp = pow(
        max(max(rgbAtMax.r, max(rgbAtMax.g, rgbAtMax.b)), 1.0e-6),
        -1.0 / 3.0);

    float t;
    if (L <= LCusp) {
        t = S * L;
    } else {
        t = S * LCusp * (L - 1.0) / (LCusp - 1.0);
        for (int refine = 0; refine < 3; ++refine) {
            float l_ = L + t * kl;
            float m_ = L + t * km;
            float s_ = L + t * ks;
            float l = l_ * l_ * l_;
            float m = m_ * m_ * m_;
            float s = s_ * s_ * s_;
            float ldt = 3.0 * kl * l_ * l_;
            float mdt = 3.0 * km * m_ * m_;
            float sdt = 3.0 * ks * s_ * s_;
            float ldt2 = 6.0 * kl * kl * l_;
            float mdt2 = 6.0 * km * km * m_;
            float sdt2 = 6.0 * ks * ks * s_;

            float rD = 4.0767416621 * l
                - 3.3077115913 * m
                + 0.2309699292 * s - 1.0;
            float r1 = 4.0767416621 * ldt
                - 3.3077115913 * mdt
                + 0.2309699292 * sdt;
            float r2 = 4.0767416621 * ldt2
                - 3.3077115913 * mdt2
                + 0.2309699292 * sdt2;

            float gD = -1.2684380046 * l
                + 2.6097574011 * m
                - 0.3413193965 * s - 1.0;
            float g1 = -1.2684380046 * ldt
                + 2.6097574011 * mdt
                - 0.3413193965 * sdt;
            float g2 = -1.2684380046 * ldt2
                + 2.6097574011 * mdt2
                - 0.3413193965 * sdt2;

            float bD = -0.0041960863 * l
                - 0.7034186147 * m
                + 1.7076147010 * s - 1.0;
            float b1 = -0.0041960863 * ldt
                - 0.7034186147 * mdt
                + 1.7076147010 * sdt;
            float b2 = -0.0041960863 * ldt2
                - 0.7034186147 * mdt2
                + 1.7076147010 * sdt2;

            float F = rD;
            float F1 = r1;
            float F2 = r2;
            if (gD > F) {
                F = gD;
                F1 = g1;
                F2 = g2;
            }
            if (bD > F) {
                F = bD;
                F1 = b1;
                F2 = b2;
            }

            float denom = F1 * F1 - 0.5 * F * F2;
            if (abs(denom) > 1.0e-9)
                t -= F * F1 / denom;
            else if (abs(F1) > 1.0e-9)
                t -= F / F1;
            t = clamp(t, 0.0, S * L);
        }
        t = clamp(t, 0.0, S * L);
    }

    if (!FA_Finite1(t) || t < 0.0)
        t = 0.0;
    return t;
}

float FA_IGN(float x, float y) {
    return fract(52.9829189 * fract(0.06711056 * x + 0.00583715 * y));
}

float FA_Fp16QuantStep(float c) {
    c = clamp(c, 0.0, 1.0);
    float exponent = floor(log2(max(c, 1.0e-8)));
    return clamp(exp2(exponent - 10.0), 5.9604645e-8, 9.765625e-4);
}

vec4 hook() {
    vec4 originalEncoded = HOOKED_texOff(0);
    if (OverallStrength <= 0.0)
        return originalEncoded;

    vec3 original = max(
        FA_Decode(originalEncoded.rgb), vec3(0.0));
    vec3 curved = FA_TONED_texOff(0).rgb;
    vec3 lab = FA_OklabFromLinear(curved);
    float L = clamp(lab.x, 0.0, 1.0);
    float C = length(lab.yz);
    vec3 outLinear;

    if (C > _FA_EPS_RATIO) {
        float hue = atan(lab.z, lab.y);
        float ch = cos(hue);
        float sh = sin(hue);
        float Cmax = FA_GamutMaxChroma(L, ch, sh);
        float x = C / max(Cmax, _FA_EPS_RATIO);
        float Cp = FA_CompressiveRolloff(
            x, GamutRolloffStart) * Cmax;
        outLinear = clamp(
            FA_LinearFromOklab(
                vec3(L, Cp * ch, Cp * sh)),
            vec3(0.0), vec3(1.0));
    } else {
        float grey = L * L * L;
        outLinear = vec3(grey);
    }

    vec3 finalLinear = mix(
        original, outLinear, OverallStrength / 100.0);
    vec3 encoded = FA_Encode(
        clamp(finalLinear, vec3(0.0), vec3(1.0)));

    if (Dithering != 0) {
        vec2 pixel = floor(gl_FragCoord.xy);
        float noise =
            FA_IGN(pixel.x, pixel.y)
            + FA_IGN(pixel.x + 5.588238, pixel.y + 3.117432)
            - 1.0;
        vec3 ditherAmplitude;
        if (DitherDepth == FA_DITHER_10) {
            ditherAmplitude = vec3(1.0 / 1023.0);
        } else if (DitherDepth == FA_DITHER_FP16) {
            ditherAmplitude = vec3(
                FA_Fp16QuantStep(encoded.r),
                FA_Fp16QuantStep(encoded.g),
                FA_Fp16QuantStep(encoded.b));
        } else {
            ditherAmplitude = vec3(1.0 / 255.0);
        }
        vec3 taperLow = smoothstep(
            vec3(0.0), ditherAmplitude, encoded);
        vec3 taperHigh = vec3(1.0)
            - smoothstep(vec3(1.0) - ditherAmplitude,
                         vec3(1.0), encoded);
        encoded += noise * ditherAmplitude
            * taperLow * taperHigh;
    }

    encoded = clamp(encoded, vec3(0.0), vec3(1.0));
    return vec4(encoded, originalEncoded.a);
}

