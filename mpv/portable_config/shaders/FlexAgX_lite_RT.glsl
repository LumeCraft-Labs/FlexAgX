// FlexAgX v2.0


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
100.0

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


//!HOOK OUTPUT
//!BIND HOOKED
//!DESC [FlexAgX_lite_RT] stateless tone map

#define _FA_LOG_MIN (-12.47393)
#define _FA_LOG_MAX (4.026069)
#define _FA_LOG_RANGE (16.499999)
#define _FA_DISPLAY_GAMMA (2.4)
#define _FA_U_B (0.05126)
#define _FA_EPS_LUMA (1.0e-4)
#define _FA_EPS_RATIO (1.0e-6)
#define _FA_LN2 (0.6931471805599453)
#define _FA_TWO_PI (6.28318530717958647692)
#define _FA_PI (3.14159265358979323846)
#define _FA_WB_CHROMA_MAX (0.20)
#define _FA_WB_CHROMA_EXCESS (0.3)

const vec3 FA_LUMA = vec3(0.2126, 0.7152, 0.0722);
const vec3 FA_WB_REFERENCE_LMS = vec3(1.0106792805, 1.0017568775, 1.0211812566);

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
    float nativeValue = FA_Native(u, gain);
    if (u < _FA_U_B) {
        float nb = FA_Native(_FA_U_B, gain);
        float secant = nb / _FA_U_B;
        float db = FA_NativeSlope(_FA_U_B, gain);
        float m0 = min(1.0, 3.0 * secant);
        float m1 = min(db, 3.0 * secant);
        float toe = FA_Hermite(
            u, 0.0, _FA_U_B, 0.0, nb, m0, m1);
        nativeValue = mix(
            nativeValue, toe, ShadowPreservation / 100.0);
    }
    return nativeValue;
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
    return mix(
        FA_NativeSlope(u, gain),
        FA_HermiteDeriv(
            u, 0.0, _FA_U_B, 0.0, nb, m0, m1),
        alpha);
}

vec3 FA_ComposedCurve(vec3 u) {
    float gain = exp2(BrightnessOffset);
    float uK = min(HighlightKnee / max(gain, _FA_EPS_LUMA), 0.85);
    float y0 = FA_BaseCurve(uK, gain);
    float slope0 = FA_BaseCurveSlope(uK, gain);
    float secantHigh = (1.0 - y0)
        / max(1.0 - uK, _FA_EPS_RATIO);
    float m0 = clamp(slope0, 0.0, 3.0 * secantHigh);
    vec3 result;
    for (int component = 0; component < 3; ++component) {
        float x = u[component];
        if (x <= 0.0)
            result[component] = 0.0;
        else if (x >= 1.0)
            result[component] = 1.0;
        else if (x > uK)
            result[component] = FA_Hermite(
                x, uK, 1.0, y0, 1.0, m0, 0.0);
        else
            result[component] = FA_BaseCurve(x, gain);
    }
    return result;
}

float FA_WrapAngle(float angle) {
    return angle - _FA_TWO_PI
        * floor((angle + _FA_PI) / _FA_TWO_PI);
}

vec3 FA_RGBToLMS(vec3 rgb) {
    return vec3(
        dot(vec3(0.4122214708, 0.5363325363, 0.0514459929), rgb),
        dot(vec3(0.2119034982, 0.6806995451, 0.1073969566), rgb),
        dot(vec3(0.0883024619, 0.2817188376, 0.6299787005), rgb));
}

vec3 FA_LMSToRGB(vec3 lms) {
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

vec3 FA_WhiteBalance(vec3 rgb, vec3 wbGain) {
    return FA_LMSToRGB(FA_RGBToLMS(rgb) * wbGain);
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
    return 1.0 - (1.0 - endValue)
        / (1.0 + 4.0 * over * over);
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
    float F = rowIndex == 0
        ? rows.x
        : (rowIndex == 1 ? rows.y : rows.z);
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
    return fract(52.9829189
        * fract(0.06711056 * x + 0.00583715 * y));
}

float FA_Fp16QuantStep(float c) {
    c = clamp(c, 0.0, 1.0);
    float exponent = floor(log2(max(c, 1.0e-8)));
    return clamp(
        exp2(exponent - 10.0),
        5.9604645e-8,
        9.765625e-4);
}

vec4 hook() {
    vec4 originalEncoded = HOOKED_texOff(0);
    if (OverallStrength <= 0.0)
        return originalEncoded;

    vec3 source = max(
        FA_Decode(originalEncoded.rgb), vec3(0.0));
    vec3 white = FA_Inset(vec3(1.0));
    vec3 toneInput = clamp(
        FA_Inset(source) / white, vec3(0.0), vec3(1.0));
    vec3 curved = clamp(
        max(FA_Outset(FA_ComposedCurve(toneInput) * white), vec3(0.0)),
        vec3(0.0), vec3(1.0));

    vec3 inputLab = FA_OklabFromLinear(source);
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
        theta = FA_WrapAngle(inputHue - curvedHue)
            * (HueRestoration / 100.0)
            * smoothstep(0.0, 0.01, inputChroma)
            * smoothstep(0.002, 0.012, inputRelativeChroma);
        ab = lab.yz;
    }

    float cs = cos(theta);
    float sn = sin(theta);
    vec3 restored = FA_LinearFromOklab(vec3(
        lab.x,
        ab.x * cs - ab.y * sn,
        ab.x * sn + ab.y * cs));
    restored = FA_WhiteBalance(restored, FA_ColorTempGain());

    vec3 restoredLab = FA_OklabFromLinear(restored);
    float L = clamp(restoredLab.x, 0.0, 1.0);
    float C = length(restoredLab.yz);
    vec3 outLinear;
    if (C > _FA_EPS_RATIO) {
        float hue = atan(restoredLab.z, restoredLab.y);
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
        source, outLinear, OverallStrength / 100.0);
    vec3 encoded = FA_Encode(
        clamp(finalLinear, vec3(0.0), vec3(1.0)));
    if (Dithering != 0) {
        vec2 pixel = floor(gl_FragCoord.xy);
        float noise =
            FA_IGN(pixel.x, pixel.y)
            + FA_IGN(pixel.x + 5.588238, pixel.y + 3.117432)
            - 1.0;
        vec3 amplitude;
        if (DitherDepth == FA_DITHER_10) {
            amplitude = vec3(1.0 / 1023.0);
        } else if (DitherDepth == FA_DITHER_FP16) {
            amplitude = vec3(
                FA_Fp16QuantStep(encoded.r),
                FA_Fp16QuantStep(encoded.g),
                FA_Fp16QuantStep(encoded.b));
        } else {
            amplitude = vec3(1.0 / 255.0);
        }
        vec3 taperLow = smoothstep(
            vec3(0.0), amplitude, encoded);
        vec3 taperHigh = vec3(1.0)
            - smoothstep(
                vec3(1.0) - amplitude, vec3(1.0), encoded);
        encoded += noise * amplitude * taperLow * taperHigh;
    }

    return vec4(
        clamp(encoded, vec3(0.0), vec3(1.0)),
        originalEncoded.a);
}

