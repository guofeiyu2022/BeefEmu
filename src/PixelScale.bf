using System;

namespace BeefEmu;

// Pixel-art enlargement (AdvMAME "Scale2x" / EPX): doubles the picture and rounds off staircase edges
// where two neighbouring colours meet, without blurring flat areas. Applied twice it gives 4x.
static class PixelScale
{
	// true when every 2x2 block of the picture has one colour (a picture that was doubled in both directions)
	public static bool IsDoubled(uint32* p, int w, int h)
	{
		for (int y = 0; y < h; y += 2)
		{
			let r0 = p + y * w;
			let r1 = r0 + w;
			for (int x = 0; x < w; x += 2)
				if (r0[x] != r0[x + 1] || r0[x] != r1[x] || r0[x] != r1[x + 1]) return false;
		}
		return true;
	}

	// dst must hold (w / 2) * (h / 2) pixels: the top-left pixel of every 2x2 block
	public static void Halve(uint32* src, int w, int h, uint32* dst)
	{
		let hw = w / 2;
		for (int y < h / 2)
			for (int x < hw)
				dst[y * hw + x] = src[(y * 2) * w + x * 2];
	}

	static float Cubic(float xIn)
	{
		float x = Math.Abs(xIn);
		if (x < 1) return 1.5f * x * x * x - 2.5f * x * x + 1;
		if (x < 2) return -0.5f * x * x * x + 2.5f * x * x - 4 * x + 2;
		return 0;
	}

	// Catmull-Rom bicubic enlargement by a whole factor k (2..4), done as two separable passes (the alpha channel is forced to opaque).
	// tmp must hold (w * k) * h pixels, dst (w * k) * (h * k) pixels.
	public static void Bicubic(uint32* src, int w, int h, int k, uint32* tmp, uint32* dst)
	{
		int32[4][4] wt = default; // [phase][tap], 8-bit fixed point; tap i reads source pixel X + i - 1
		for (int p < k)
		{
			float u = (p + 0.5f) / k - 0.5f;
			int32 sum = 0;
			for (int i < 4)
			{
				wt[p][i] = (int32)Math.Round(Cubic(u - (i - 1)) * 256.0f);
				sum += wt[p][i];
			}
			wt[p][1] += 256 - sum; // the weights add up to exactly 256
		}
		let tw = w * k;
		for (int y < h)
		{
			let row = src + y * w;
			for (int x < w)
			{
				uint32[4] c = default;
				for (int i < 4) c[i] = row[Math.Min(Math.Max(x + i - 1, 0), w - 1)];
				for (int p < k)
				{
					uint32 o = 0xff000000;
					for (int sh = 0; sh < 24; sh += 8)
					{
						int32 v = 128;
						for (int i < 4) v += wt[p][i] * (int32)((c[i] >> sh) & 0xff);
						v >>= 8;
						o |= (uint32)Math.Min(Math.Max(v, 0), 255) << sh;
					}
					tmp[y * tw + x * k + p] = o;
				}
			}
		}
		for (int y < h)
		{
			for (int q < k)
			{
				let orow = dst + (y * k + q) * tw;
				uint32*[4] rows = default;
				for (int i < 4) rows[i] = tmp + Math.Min(Math.Max(y + i - 1, 0), h - 1) * tw;
				for (int x < tw)
				{
					uint32 o = 0xff000000;
					for (int sh = 0; sh < 24; sh += 8)
					{
						int32 v = 128;
						for (int i < 4) v += wt[q][i] * (int32)((rows[i][x] >> sh) & 0xff);
						v >>= 8;
						o |= (uint32)Math.Min(Math.Max(v, 0), 255) << sh;
					}
					orow[x] = o;
				}
			}
		}
	}

	// dst must hold (2 * w) * (2 * h) pixels
	public static void Scale2x(uint32* src, int w, int h, uint32* dst)
	{
		let dw = w * 2;
		for (int y < h)
		{
			let up = src + (y > 0 ? y - 1 : 0) * w;
			let mid = src + y * w;
			let dn = src + (y < h - 1 ? y + 1 : y) * w;
			let o0 = dst + (y * 2) * dw;
			let o1 = o0 + dw;
			for (int x < w)
			{
				let l = x > 0 ? x - 1 : 0;
				let r = x < w - 1 ? x + 1 : x;
				let b = up[x];
				let d = mid[l];
				let e = mid[x];
				let f = mid[r];
				let hh = dn[x];
				if (b != hh && d != f)
				{
					o0[x * 2] = d == b ? d : e;
					o0[x * 2 + 1] = b == f ? f : e;
					o1[x * 2] = d == hh ? d : e;
					o1[x * 2 + 1] = hh == f ? f : e;
				}
				else
				{
					o0[x * 2] = e; o0[x * 2 + 1] = e;
					o1[x * 2] = e; o1[x * 2 + 1] = e;
				}
			}
		}
	}
}
