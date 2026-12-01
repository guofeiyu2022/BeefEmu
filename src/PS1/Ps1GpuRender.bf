// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Port of ares/ps1/gpu/renderer.cpp: the PS1 GPU software rasterizer. ares runs it on a render thread; here every
// primitive is rendered synchronously when it is queued (the cycle counters it updates are identical).
using System;

namespace BeefEmu.PS1;

struct GColor
{
	public uint8 r, g, b;

	public static GColor FromRGB(int32 r, int32 g, int32 b)
	{
		return .() { r = (uint8)Math.Clamp(r, 0, 255), g = (uint8)Math.Clamp(g, 0, 255), b = (uint8)Math.Clamp(b, 0, 255) };
	}

	public uint16 To16() => (uint16)(((uint32)r >> 3) | (((uint32)g >> 3) << 5) | (((uint32)b >> 3) << 10));
}

struct GVertex
{
	public int32 x, y;     // Point
	public int32 u, v;     // Texel
	public uint8 r, g, b;  // Color

	public void SetPoint(uint32 data) mut
	{
		x = (int32)((data & 0x7ff) << 21) >> 21;
		y = (int32)(((data >> 16) & 0x7ff) << 21) >> 21;
	}

	public void SetPointXY(int32 px, int32 py) mut { x = px; y = py; }
	public void SetTexel(uint32 data) mut { u = (int32)(data & 0xff); v = (int32)((data >> 8) & 0xff); }
	public void SetColor(uint32 data) mut { r = (uint8)data; g = (uint8)(data >> 8); b = (uint8)(data >> 16); }
	public GColor Color => .() { r = r, g = g, b = b };
}

struct GPoint { public int32 x, y; }

interface ISpanDraw
{
	void Draw(int32 x, uint16* destination);
}

class GpuRender
{
	// rendering flags
	public const uint32 None = 0, Raw = 1, Alpha = 2, Texture = 4, Shade = 8, Dither = 16, Fill = 32, Line = 64, Rectangle = 128;

	Gpu gpu;

	public uint32 command;
	public bool dithering;
	public bool interlacedRendering;
	public bool activeLineLSB;
	public uint32 semiTransparency;
	public bool checkMaskBit, forceMaskBit;
	public int32 drawingAreaOriginX1, drawingAreaOriginY1, drawingAreaOriginX2, drawingAreaOriginY2;
	public int32 drawingAreaOffsetX, drawingAreaOffsetY;
	public uint32 textureDepth;
	public uint32 texturePageBaseX, texturePageBaseY;
	public uint32 texturePaletteX, texturePaletteY;
	public uint32 texelMaskX, texelMaskY, texelOffsetX, texelOffsetY;
	public uint32 texelErrorMask;
	public bool textureFlipX, textureFlipY;

	public GVertex v0, v1, v2, v3;
	public int32 sizeW, sizeH;

	static readonly double CpuToGpuClocks = 53693175.0 / 33868800.0;

	public this(Gpu g) { gpu = g; }

	// ---- helpers ----
	static int32 Weight(GPoint a, GPoint b, GPoint c)
	{
		return (b.x - a.x) * (c.y - a.y) - (c.x - a.x) * (b.y - a.y);
	}

	static GPoint P(GVertex v) => .() { x = v.x, y = v.y };

	static int32 DrawableArea(GPoint a, GPoint b, GPoint c)
	{
		int32 minx = Math.Min(a.x, Math.Min(b.x, c.x)), miny = Math.Min(a.y, Math.Min(b.y, c.y));
		int32 maxx = Math.Max(a.x, Math.Max(b.x, c.x)), maxy = Math.Max(a.y, Math.Max(b.y, c.y));
		if (maxx - minx >= 1024 || maxy - miny >= 512) return 0;
		return Weight(a, b, c);
	}

	static void Delta(GPoint a, GPoint b, GPoint c, int32[3] d, int32 area, out int32 dx, out int32 dy)
	{
		int64 x = (int64)(b.y - c.y) * d[0] + (int64)(c.y - a.y) * d[1] + (int64)(a.y - b.y) * d[2];
		int64 y = (int64)(c.x - b.x) * d[0] + (int64)(a.x - c.x) * d[1] + (int64)(b.x - a.x) * d[2];
		dx = (int32)((x << 12) / area);
		dy = (int32)((y << 12) / area);
	}

	static int32 I11(int32 v) => (v << 21) >> 21;

	public void LoadCLUTCache()
	{
		if (textureDepth >= 2) return;

		uint32 tag = ((texturePaletteY << 6) | (texturePaletteX >> 4)) & 0x7fff;
		if (textureDepth == 0)
		{
			if (gpu.mClutCacheTag4 != tag)
			{
				gpu.mClutCacheTag4 = tag;
				LoadClut(16);
			}
			return;
		}

		if (gpu.mClutCacheTag8 != tag)
		{
			gpu.mClutCacheTag8 = tag;
			gpu.mClutCacheTag4 = tag;
			LoadClut(256);
		}
		else if (gpu.mClutCacheTag4 != tag)
		{
			gpu.mClutCacheTag4 = tag;
			LoadClut(16);
		}
	}

	void LoadClut(uint32 count)
	{
		gpu.mTextureCycles += (uint32)(count * CpuToGpuClocks);
		for (uint32 index < count)
			gpu.mClutCache[index] = gpu.mVram2D[texturePaletteY & 511][(texturePaletteX + index) & 1023];
	}

	uint32 ReadTexture(uint32 byteXIn, uint32 y)
	{
		uint32 byteX = byteXIn & 2047;
		uint32 cacheIndex = textureDepth == 0
			? ((byteX >> 3) & 0x03) | ((y << 2) & 0xfc)
			: ((byteX >> 3) & 0x07) | ((y << 3) & 0xf8);
		var entry = ref gpu.mTextureCache[cacheIndex];
		uint32 tag = (y << 11) | (byteX & 0x7f8);

		if (entry.tag != tag)
		{
			gpu.mTextureCycles += 13;
			uint32 baseX = (byteX >> 1) & ~3U;
			if (tag >= 0x100000)
			{
				entry.data[0] = 0x7fff; entry.data[1] = 0x7fff; entry.data[2] = 0x7fff; entry.data[3] = 0x7fff;
			}
			else
			{
				entry.data[0] = gpu.mVram2D[y & 511][(baseX + 0) & 1023];
				entry.data[1] = gpu.mVram2D[y & 511][(baseX + 1) & 1023];
				entry.data[2] = gpu.mVram2D[y & 511][(baseX + 2) & 1023];
				entry.data[3] = gpu.mVram2D[y & 511][(baseX + 3) & 1023];
			}
			entry.tag = tag;
		}

		return entry.data[(byteX >> 1) & 3];
	}

	uint32 Texel(int32 px, int32 py)
	{
		int32 bx = (int32)texturePageBaseX;
		int32 by = (int32)texturePageBaseY;
		int32 tx = (int32)(uint8)px;
		int32 ty = (int32)((uint8)py & texelMaskY | texelOffsetY);

		if (texelErrorMask != 0 && ((uint32)tx & texelErrorMask) == 0)
		{
			tx = (int32)(uint8)(tx - 1);
			tx = (int32)(uint8)((uint32)tx & texelMaskX | texelOffsetX);
			if (textureDepth == 0 && (tx & 8) == 0)
			{
				tx = (int32)(uint8)(tx + 1);
			}
		}
		else
		{
			tx = (int32)(uint8)((uint32)tx & texelMaskX | texelOffsetX);
		}

		if (textureDepth == 0) // 4bpp
		{
			uint32 byteX = (uint32)((tx >> 1) + (bx << 1));
			uint32 index = ReadTexture(byteX, (uint32)(ty + by));
			uint32 entry = ((index >> (int)((byteX & 1) * 8)) >> (int)((tx & 1) * 4)) & 15;
			LoadCLUTCache();
			return gpu.mClutCache[entry];
		}

		if (textureDepth == 1) // 8bpp
		{
			uint32 byteX = (uint32)(tx + (bx << 1));
			uint32 index = ReadTexture(byteX, (uint32)(ty + by));
			uint32 entry = (index >> (int)((byteX & 1) * 8)) & 255;
			LoadCLUTCache();
			return gpu.mClutCache[entry];
		}

		return ReadTexture((uint32)((tx + bx) << 1), (uint32)(ty + by));
	}

	GColor DitherColor(int32 px, int32 py, GColor cIn)
	{
		var c = cIn;
		if (dithering)
		{
			let table = gpu.mDitherTable;
			int off = (((py & 3) * 4) + (px & 3)) * 256;
			c.r = table[off + c.r];
			c.g = table[off + c.g];
			c.b = table[off + c.b];
		}
		return c;
	}

	static GColor Modulate(GColor texel, GColor color)
	{
		GColor t = texel;
		t.r = (uint8)Math.Min(255, ((int32)color.r * (int32)(t.r & 0xf8)) >> 7);
		t.g = (uint8)Math.Min(255, ((int32)color.g * (int32)(t.g & 0xf8)) >> 7);
		t.b = (uint8)Math.Min(255, ((int32)color.b * (int32)(t.b & 0xf8)) >> 7);
		return t;
	}

	uint32 AlphaBlend(uint32 aboveIn, uint32 belowIn)
	{
		var above = aboveIn & 0xffff;
		var below = belowIn & 0xffff;
		switch (semiTransparency)
		{
		case 0:
			{
				below |= 0x8000;
				return (((above + below) - ((above ^ below) & 0x0421)) >> 1) & 0xffff;
			}
		case 1:
			{
				below &= ~0x8000U;
				uint32 sum = above + below;
				uint32 carry = (sum - ((above ^ below) & 0x8421)) & 0x8420;
				return ((sum - carry) | (carry - (carry >> 5))) & 0xffff;
			}
		case 2:
			{
				below |= 0x8000;
				above &= ~0x8000U;
				uint32 diff = below - above + 0x108420;
				uint32 borrow = (diff - ((below ^ above) & 0x108420)) & 0x108420;
				return ((diff - borrow) & (borrow - (borrow >> 5))) & 0xffff;
			}
		default:
			{
				above = ((above >> 2) & 0x1ce7) | 0x8000;
				below &= ~0x8000U;
				uint32 sum = above + below;
				uint32 carry = (sum - ((above ^ below) & 0x8421)) & 0x8420;
				return ((sum - carry) | (carry - (carry >> 5))) & 0xffff;
			}
		}
	}

	public void Pixel(uint32 flags, int32 px, int32 py, GColor rgb, int32 u, int32 v, uint16* destinationIn)
	{
		if (interlacedRendering && (((uint32)py & 1) != 0) == activeLineLSB) return;

		GColor above;
		bool transparent;
		bool maskBit = forceMaskBit;

		if ((flags & Texture) != 0)
		{
			uint32 pixel = Texel(u, v);
			if (pixel == 0) return;

			transparent = (pixel >> 15) != 0;
			if ((flags & Alpha) != 0 && (flags & Rectangle) != 0)
			{
				if (transparent) gpu.mTextureBlendPixels++;
			}
			maskBit = maskBit || transparent;
			if ((flags & Raw) != 0) above = Gpu.Color16(pixel);
			else above = Modulate(Gpu.Color16(pixel), rgb);
		}
		else
		{
			transparent = true;
			above = rgb;
		}
		if ((flags & Dither) != 0)
		{
			above = DitherColor(px, py, above);
		}

		uint16* destination = destinationIn;
		if (destination == null) destination = &gpu.mVram2D[py & 511][px & 1023];
		uint32 input = *destination;
		uint32 output = above.To16();

		if ((flags & Alpha) != 0)
		{
			if (transparent) output = AlphaBlend(output | 0x8000, input);
		}
		if ((flags & Texture) == 0)
		{
			output &= 0x7fff;
		}

		if (((input >> 15) & 1) != 0 && checkMaskBit) return;
		*destination = (uint16)(output | (maskBit ? 0x8000U : 0));
	}

	public void WriteSpan(int32 x, int32 y, int32 width, ISpanDraw draw)
	{
		uint16[18] buffer = default;
		int32 pending = 0;
		int32 written = 0;
		int32 rendered = 0;
		int32 batch = 17;
		int32 tail = (x & 1) != 0 ? 2 : 1;
		while (rendered < width)
		{
			int32 count = Math.Min(batch, width - rendered);
			for (int32 i = 0; i < count; i++)
				buffer[pending + i] = gpu.mVram2D[y & 511][(x + rendered + i) & 1023];
			for (int32 i = 0; i < count; i++)
				draw.Draw(x + rendered + i, &buffer[pending + i]);
			rendered += count;
			pending += count;
			int32 drain = rendered == width ? pending : pending - tail;
			for (int32 i = 0; i < drain; i++)
				gpu.mVram2D[y & 511][(x + written++) & 1023] = buffer[i];
			pending -= drain;
			for (int32 i = 0; i < pending; i++) buffer[i] = buffer[drain + i];
			batch = 16;
		}
	}

	// ---- line ----
	static int64 DivideRound(int64 delta, int32 steps)
	{
		int64 rem = delta % steps; int64 adj = rem != 0 ? (delta > 0 ? 1L : -1L) : 0L; return delta / steps + adj;
	}

	public void LineOp(uint32 flags)
	{
		if (v0.x > v1.x || (v0.x == v1.x && v0.y != v1.y)) { let t = v0; v0 = v1; v1 = t; }

		int32 dx0 = v1.x - v0.x, dy0 = v1.y - v0.y;
		if (Math.Abs(dx0) >= 1024 || Math.Abs(dy0) >= 512) return;

		int32 steps = Math.Abs(dx0) > Math.Abs(dy0) ? Math.Abs(dx0) : Math.Abs(dy0);
		if (steps == 0)
		{
			int32 px = I11(v0.x + drawingAreaOffsetX), py = I11(v0.y + drawingAreaOffsetY);
			if (px >= drawingAreaOriginX1 && px <= drawingAreaOriginX2 && py >= drawingAreaOriginY1 && py <= drawingAreaOriginY2)
			{
				Pixel(flags | Dither, px, py, v0.Color, 0, 0, null);
			}
			return;
		}

		const int32 VertexBits = 32;
		const int64 VertexHalf = 1L << (VertexBits - 1);
		const int64 VertexBias = 1024;
		const int64 VertexFixedMask = (1L << (11 + VertexBits)) - 1;
		const int64 VertexFixedSign = 1L << (10 + VertexBits);

		int64 dx = DivideRound((int64)dx0 << VertexBits, steps);
		int64 dy = DivideRound((int64)dy0 << VertexBits, steps);
		int64 x = ((int64)v0.x << VertexBits) + VertexHalf - VertexBias;
		int64 y = ((int64)v0.y << VertexBits) + VertexHalf - (dy < 0 ? VertexBias : 0);

		x += (int64)drawingAreaOffsetX << VertexBits;
		y += (int64)drawingAreaOffsetY << VertexBits;

		x &= VertexFixedMask;
		if ((x & VertexFixedSign) != 0) x |= ~VertexFixedMask;
		y &= VertexFixedMask;
		if ((y & VertexFixedSign) != 0) y |= ~VertexFixedMask;

		int32 r = ((int32)v0.r << 12) | (1 << 11);
		int32 g = ((int32)v0.g << 12) | (1 << 11);
		int32 b = ((int32)v0.b << 12) | (1 << 11);
		int32 dr = 0, dg = 0, db = 0;
		if ((flags & Shade) != 0)
		{
			dr = (((int32)v1.r - v0.r) << 12) / steps;
			dg = (((int32)v1.g - v0.g) << 12) / steps;
			db = (((int32)v1.b - v0.b) << 12) / steps;
		}

		for (uint32 step = 0; step < (uint32)steps + 1; step++)
		{
			int32 px = (int32)(x >> VertexBits), py = (int32)(y >> VertexBits);
			if (px >= drawingAreaOriginX1 && px <= drawingAreaOriginX2 && py >= drawingAreaOriginY1 && py <= drawingAreaOriginY2)
			{
				Pixel(flags | Dither, px, py, GColor.FromRGB(r >> 12, g >> 12, b >> 12), 0, 0, null);
			}
			x += dx; y += dy;
			if ((flags & Shade) != 0) { r += dr; g += dg; b += db; }
		}
	}

	// ---- triangle ----
	struct Edge
	{
		public int32 y0, y1;
		public int64 x, step;
		public bool active;
	}

	static Edge MakeEdge(GVertex from, GVertex to)
	{
		const int32 EdgeBits = 20;
		const int64 EdgeFraction = (1L << EdgeBits) - 1;
		Edge edge = default;
		if (from.y == to.y) return edge;
		int32 height = Math.Abs(to.y - from.y);
		edge.y0 = from.y;
		edge.y1 = to.y;
		edge.x = ((int64)from.x << EdgeBits) | EdgeFraction;
		edge.step = ((int64)(to.x - from.x) << EdgeBits) / height;
		if (edge.step < 0) edge.step--;
		if (to.y < from.y) edge.step = -edge.step;
		edge.active = true;
		return edge;
	}

	static int64 EdgeXAt(Edge edge, int32 y) => edge.x + edge.step * (y - edge.y0);

	class TriSpan : ISpanDraw
	{
		public GpuRender r;
		public uint32 flags;
		public int32 screenY;
		public int64 rPoint, gPoint, bPoint, uPoint, vPoint;
		public int32 drx, dgx, dbx, dux, dvx;
		public uint32 pixels;

		public void Draw(int32 x, uint16* destination)
		{
			if (x >= r.drawingAreaOriginX1 && x <= r.drawingAreaOriginX2 && screenY >= r.drawingAreaOriginY1 && screenY <= r.drawingAreaOriginY2)
			{
				GColor c = GColor.FromRGB((int32)Math.Clamp(rPoint >> 12, 0L, 255L), (int32)Math.Clamp(gPoint >> 12, 0L, 255L), (int32)Math.Clamp(bPoint >> 12, 0L, 255L));
				if ((flags & Texture) != 0) r.Pixel(flags, x, screenY, c, (int32)(uPoint >> 12), (int32)(vPoint >> 12), destination);
				else r.Pixel(flags, x, screenY, c, 0, 0, destination);
				pixels++;
			}

			rPoint += drx; gPoint += dgx; bPoint += dbx;
			if ((flags & Texture) != 0) { uPoint += dux; vPoint += dvx; }
		}
	}

	TriSpan mTri = new .() ~ delete _; // allocated up front: drawing runs on emulation fibers, which must not allocate

	public void Triangle(uint32 flags)
	{
		const int32 EdgeBits = 20;

		bool dithBase = (((flags & Shade) != 0 && !((flags & Texture) != 0 && (flags & Raw) != 0))
			|| ((flags & Texture) != 0 && (flags & Raw) == 0)) && (flags & Rectangle) == 0;
		uint32 dithering2 = dithBase ? Dither : 0;
		uint32 pflags = flags | dithering2;

		if ((flags & Texture) != 0) LoadCLUTCache();

		var g0 = v0;
		var g1 = v1;
		var g2 = v2;

		int32 signedArea = DrawableArea(P(g0), P(g1), P(g2));
		int32 area = signedArea;
		if (area == 0) return; // do not render colinear triangles
		if (area < 0) { let t = g1; g1 = g2; g2 = t; area = -area; }

		int32 drx = 0, dry = 0, dgx = 0, dgy = 0, dbx = 0, dby = 0, dux = 0, duy = 0, dvx = 0, dvy = 0;
		int64 rBase = (int64)g0.r << 12;
		int64 gBase = (int64)g0.g << 12;
		int64 bBase = (int64)g0.b << 12;
		int64 uBase = 0;
		int64 vBase = 0;

		if ((flags & Shade) != 0)
		{
			int32[3] rr = .(g0.r, g1.r, g2.r);
			int32[3] gg = .(g0.g, g1.g, g2.g);
			int32[3] bb = .(g0.b, g1.b, g2.b);
			Delta(P(g0), P(g1), P(g2), rr, area, out drx, out dry);
			Delta(P(g0), P(g1), P(g2), gg, area, out dgx, out dgy);
			Delta(P(g0), P(g1), P(g2), bb, area, out dbx, out dby);
		}

		if ((flags & Texture) != 0)
		{
			int32[3] uu = .(g0.u, g1.u, g2.u);
			int32[3] vv = .(g0.v, g1.v, g2.v);
			Delta(P(g0), P(g1), P(g2), uu, area, out dux, out duy);
			Delta(P(g0), P(g1), P(g2), vv, area, out dvx, out dvy);
		}

		var xs0 = v0;
		var xs1 = v1;
		var xs2 = v2;
		if (xs1.y < xs0.y) { let t = xs0; xs0 = xs1; xs1 = t; }
		if (xs2.y < xs1.y) { let t = xs1; xs1 = xs2; xs2 = t; }
		if (xs1.y < xs0.y) { let t = xs0; xs0 = xs1; xs1 = t; }
		if (signedArea < 0) { let t = xs0; xs0 = xs2; xs2 = t; }
		if (xs1.x < xs0.x) { let t = xs0; xs0 = xs1; xs1 = t; }
		if (xs2.x < xs1.x) { let t = xs1; xs1 = xs2; xs2 = t; }
		if (xs1.x < xs0.x) { let t = xs0; xs0 = xs1; xs1 = t; }

		if ((flags & Shade) != 0)
		{
			rBase = ((int64)xs0.r << 12) + (1 << 11);
			gBase = ((int64)xs0.g << 12) + (1 << 11);
			bBase = ((int64)xs0.b << 12) + (1 << 11);
		}
		if ((flags & Texture) != 0)
		{
			uBase = ((int64)xs0.u << 12) + (1 << 11);
			vBase = ((int64)xs0.v << 12) + (1 << 11);
		}

		let span = mTri;
		span.r = this;
		span.flags = pflags;
		span.drx = drx; span.dgx = dgx; span.dbx = dbx; span.dux = dux; span.dvx = dvx;

		// drawPart / drawSpan
		uint32 DrawSpanFn(int32 y, int32 xStart, int32 xEnd)
		{
			if (xEnd <= xStart) return 0;
			span.pixels = 0;
			int32 screenX = I11(xStart + drawingAreaOffsetX);
			int32 screenY = I11(xs0.y + drawingAreaOffsetY) + (y - xs0.y);
			int32 baseX = I11(xs0.x + drawingAreaOffsetX);
			int32 baseY = I11(xs0.y + drawingAreaOffsetY);
			int64 rPoint = rBase + (int64)drx * (screenX - baseX) + (int64)dry * (screenY - baseY);
			int64 gPoint = gBase + (int64)dgx * (screenX - baseX) + (int64)dgy * (screenY - baseY);
			int64 bPoint = bBase + (int64)dbx * (screenX - baseX) + (int64)dby * (screenY - baseY);
			int64 uPoint = uBase + (int64)dux * (screenX - baseX) + (int64)duy * (screenY - baseY);
			int64 vPoint = vBase + (int64)dvx * (screenX - baseX) + (int64)dvy * (screenY - baseY);

			int32 skip = Math.Max(0, drawingAreaOriginX1 - screenX);
			int32 width = Math.Min(xEnd - xStart - skip, drawingAreaOriginX2 + 1 - (screenX + skip));
			if (width <= 0 || screenY < drawingAreaOriginY1 || screenY > drawingAreaOriginY2) return 0;
			screenX += skip;
			rPoint += (int64)drx * skip; gPoint += (int64)dgx * skip; bPoint += (int64)dbx * skip;
			uPoint += (int64)dux * skip; vPoint += (int64)dvx * skip;

			span.screenY = screenY;
			span.rPoint = rPoint; span.gPoint = gPoint; span.bPoint = bPoint; span.uPoint = uPoint; span.vPoint = vPoint;
			if ((flags & Texture) != 0)
			{
				WriteSpan(screenX, screenY, width, span);
			}
			else
			{
				int32 first = screenX;
				for (int32 x = first; x < first + width; x++) span.Draw(x, null);
			}
			return span.pixels;
		}

		uint32 DrawPartFn(int32 yStart, int32 yEnd, Edge left, Edge right)
		{
			if (yEnd == yStart) return 0;
			uint32 pixels = 0;
			bool up = yEnd < yStart;
			int32 step = up ? -1 : 1;
			for (int32 row = yStart; row != yEnd; row += step)
			{
				int32 y = row - (up ? 1 : 0);
				int64 xa = EdgeXAt(left, y);
				int64 xb = EdgeXAt(right, y);
				if (xa < xb)
				{
					pixels += DrawSpanFn(y, (int32)(xa >> EdgeBits), (int32)(xb >> EdgeBits));
				}
			}
			return pixels;
		}

		var t0 = g0;
		var t1 = g1;
		var t2 = g2;
		if (t1.y < t0.y) { let t = t0; t0 = t1; t1 = t; }
		if (t2.y < t1.y) { let t = t1; t1 = t2; t2 = t; }
		if (t1.y < t0.y) { let t = t0; t0 = t1; t1 = t; }

		if (t0.y != t2.y)
		{
			bool minorLeft = Weight(P(t0), P(t1), P(t2)) < 0;
			uint32 Part(int32 start, int32 end, Edge minor, Edge major)
			{
				return minorLeft ? DrawPartFn(start, end, minor, major) : DrawPartFn(start, end, major, minor);
			}
			if (xs0.y == t0.y)
			{
				let major = MakeEdge(t0, t2);
				Part(t0.y, t1.y, MakeEdge(t0, t1), major);
				Part(t1.y, t2.y, MakeEdge(t1, t2), major);
			}
			else if (xs0.y == t2.y)
			{
				let major = MakeEdge(t2, t0);
				Part(t2.y, t1.y, MakeEdge(t2, t1), major);
				Part(t1.y, t0.y, MakeEdge(t1, t0), major);
			}
			else
			{
				let major = MakeEdge(t0, t2);
				Part(t1.y, t2.y, MakeEdge(t1, t2), major);
				Part(t1.y, t0.y, MakeEdge(t1, t0), major);
			}
		}
	}

	public void Quadrilateral(uint32 flags)
	{
		let q0 = v0; let q1 = v1; let q2 = v2; let q3 = v3;
		v0 = q0; v1 = q1; v2 = q2;
		Triangle(flags);
		v0 = q1; v1 = q2; v2 = q3;
		Triangle(flags);

		v0 = q0; v1 = q1; v2 = q2; v3 = q3;
	}

	// ---- rectangle ----
	class RectSpan : ISpanDraw
	{
		public GpuRender r;
		public uint32 flags;
		public int32 y;
		public int32 uLine, v, uinc;
		public uint32 pixels;

		public void Draw(int32 x, uint16* destination)
		{
			r.Pixel(flags | Rectangle, x, y, r.v0.Color, (int32)(uint8)uLine, (int32)(uint8)v, destination);
			uLine += uinc;
			pixels++;
		}
	}

	RectSpan mRect = new .() ~ delete _;

	public void RectangleOp(uint32 flags)
	{
		if ((flags & Texture) != 0) LoadCLUTCache();

		int32 x0 = I11(v0.x + drawingAreaOffsetX);
		int32 y0 = I11(v0.y + drawingAreaOffsetY);
		int32 x1 = x0 + sizeW;
		int32 y1 = y0 + sizeH;
		if (sizeW == 0 || sizeH == 0) return;
		if (x1 <= drawingAreaOriginX1 || y1 <= drawingAreaOriginY1) return;
		if (x0 > drawingAreaOriginX2 || y0 > drawingAreaOriginY2) return;

		int32 u = v0.u;
		int32 v = v0.v;
		int32 uinc = 1;
		int32 vinc = 1;

		if ((flags & Texture) != 0)
		{
			texelErrorMask = !textureFlipX && (v0.u & 1) != 0 ? (textureDepth < 2 ? 0x07U : 0x03U) : 0;
			if (textureFlipX)
			{
				u = v0.u | 1;
				uinc = -1;
			}
			if (textureFlipY)
			{
				vinc = -1;
			}
		}

		int32 xStart = Math.Max(x0, drawingAreaOriginX1);
		int32 yStart = Math.Max(y0, drawingAreaOriginY1);
		int32 xEnd = Math.Min(x1, drawingAreaOriginX2 + 1);
		int32 yEnd = Math.Min(y1, drawingAreaOriginY2 + 1);
		if ((flags & Texture) != 0)
		{
			u += (xStart - x0) * uinc;
			v += (yStart - y0) * vinc;
		}

		let span = mRect;
		span.r = this;
		span.flags = flags;
		span.uinc = uinc;

		for (int32 y = yStart; y < yEnd; y++)
		{
			if ((flags & Texture) != 0)
			{
				span.y = y; span.uLine = u; span.v = v;
				WriteSpan(xStart, y, xEnd - xStart, span);
			}
			else
			{
				for (int32 x = xStart; x < xEnd; x++)
					Pixel(flags | Rectangle, x, y, v0.Color, 0, 0, null);
			}
			if ((flags & Texture) != 0) v += vinc;
		}

		if ((flags & Texture) != 0) texelErrorMask = 0;
	}

	public void FillOp()
	{
		uint16 color = v0.Color.To16();
		for (int32 y = 0; y < sizeH; y++)
		{
			if (interlacedRendering && ((((uint32)(y + v0.y)) & 1) != 0) == activeLineLSB) continue;
			for (int32 x = 0; x < sizeW; x++)
			{
				int32 vy = (y + v0.y) & 511;
				int32 vx = (x + v0.x) & 1023;
				gpu.mVram2D[vy][vx] = color;
			}
		}
	}

	// ---- timing ----
	const double FittedWidth = 320.0;
	static readonly double RectScanline = 5.00 * (53693175.0 / 33868800.0);
	static readonly double PolyScanline = 4.75 * (53693175.0 / 33868800.0);

	public uint32 DrawCycles()
	{
		uint32 cmd = command;
		bool semi = (cmd & 2) != 0;
		bool textured = (cmd & 4) != 0;
		double perPixel = 0.0;
		double perScanline = 0.0;
		uint32 pixels = 0;
		uint32 scanlines = 0;

		if (cmd == 0x02)
		{
			pixels = (uint32)(sizeW * sizeH);
			perPixel = 0.137;
		}
		else if (cmd >= 0x20 && cmd <= 0x3f)
		{
			int32 first = DrawableArea(P(v0), P(v1), P(v2));
			int32 second = (cmd & 8) != 0 ? DrawableArea(P(v1), P(v2), P(v3)) : 0;
			if (first == 0 && second == 0) return 0;
			pixels = (uint32)Math.Abs(first) >> 1;
			if (second != 0) pixels += (uint32)Math.Abs(second) >> 1;
			int32 ox = drawingAreaOffsetX, oy = drawingAreaOffsetY;
			GVertex origin = first != 0 ? v0 : v1;
			int32 x0 = origin.x + ox, x1 = x0, y0 = origin.y + oy, y1 = y0;
			void Extend(GVertex v)
			{
				x0 = Math.Min(x0, v.x + ox); x1 = Math.Max(x1, v.x + ox);
				y0 = Math.Min(y0, v.y + oy); y1 = Math.Max(y1, v.y + oy);
			}
			Extend(v1); Extend(v2);
			if (second != 0) Extend(v3);
			int64 full = (int64)(x1 - x0 + 1) * (y1 - y0 + 1);
			int32 cx0 = Math.Max(x0, drawingAreaOriginX1), cx1 = Math.Min(x1, drawingAreaOriginX2);
			int32 cy0 = Math.Max(y0, drawingAreaOriginY1), cy1 = Math.Min(y1, drawingAreaOriginY2);
			int64 clipped = (int64)Math.Max(0, cx1 - cx0 + 1) * Math.Max(0, cy1 - cy0 + 1);
			if (clipped == 0) return 0;
			if (full > 0) pixels = (uint32)((int64)pixels * clipped / full);
			scanlines = (uint32)Math.Max(0, Math.Min(cy1, y1) - Math.Max(cy0, y0) + 1);
			perScanline = PolyScanline;
			perPixel = (textured || (cmd & 0x10) != 0 ? 1.746 : (semi ? 1.314 : 0.873)) - PolyScanline / FittedWidth;
		}
		else if (cmd >= 0x40 && cmd <= 0x5f)
		{
			int32 dx = v1.x - v0.x, dy = v1.y - v0.y;
			if (Math.Abs(dx) >= 1024 || Math.Abs(dy) >= 512) return 0;
			int32 x0 = I11(v0.x + drawingAreaOffsetX);
			int32 y0 = I11(v0.y + drawingAreaOffsetY);
			int32 x1 = I11(v1.x + drawingAreaOffsetX);
			int32 y1 = I11(v1.y + drawingAreaOffsetY);
			if (Math.Max(x0, x1) < drawingAreaOriginX1 || Math.Min(x0, x1) > drawingAreaOriginX2
				|| Math.Max(y0, y1) < drawingAreaOriginY1 || Math.Min(y0, y1) > drawingAreaOriginY2) return 0;
			pixels = (uint32)Math.Max(dx < 0 ? -dx : dx, dy < 0 ? -dy : dy);
			perPixel = 1.0;
		}
		else if (cmd >= 0x60 && cmd <= 0x7f)
		{
			int32 x0 = I11(v0.x + drawingAreaOffsetX);
			int32 y0 = I11(v0.y + drawingAreaOffsetY);
			int32 x1 = x0 + sizeW;
			int32 y1 = y0 + sizeH;
			int32 width = Math.Max(0, Math.Min(x1, drawingAreaOriginX2 + 1) - Math.Max(x0, drawingAreaOriginX1));
			int32 height = Math.Max(0, Math.Min(y1, drawingAreaOriginY2 + 1) - Math.Max(y0, drawingAreaOriginY1));
			if (width == 0 || height == 0) return 0;
			pixels = (uint32)(width * height);
			scanlines = (uint32)height;
			perScanline = RectScanline;
			perPixel = (!textured && semi ? 1.298 : 0.858) - RectScanline / FittedWidth;
		}
		else
		{
			return 0;
		}

		if (interlacedRendering && ((cmd >= 0x20 && cmd <= 0x3f) || (cmd >= 0x60 && cmd <= 0x7f)))
		{
			pixels /= 2;
			if (scanlines != 0) { scanlines = scanlines / 2; if (scanlines < 1) scanlines = 1; }
		}

		return (uint32)(pixels * perPixel + scanlines * perScanline);
	}

	public void Execute()
	{
		uint32 cmd = command;
		if (cmd == 0x102) { gpu.InvalidateTextureCache(); return; }
		if (cmd == 0x103) { gpu.InvalidateCache(); return; }
		if (cmd == 0x02) { FillOp(); return; }
		if (cmd >= 0x20 && cmd <= 0x3f)
		{
			uint32 flags = ((cmd & 1) != 0 ? Raw : 0U) | ((cmd & 2) != 0 ? Alpha : 0U) | ((cmd & 4) != 0 ? Texture : 0U) | ((cmd & 0x10) != 0 ? Shade : 0U);
			if ((cmd & 8) != 0) Quadrilateral(flags); else Triangle(flags);
			return;
		}
		if (cmd >= 0x40 && cmd <= 0x5f)
		{
			uint32 flags = ((cmd & 2) != 0 ? Alpha : 0U) | ((cmd & 0x10) != 0 ? Shade : 0U);
			LineOp(flags);
			return;
		}
		if (cmd >= 0x60 && cmd <= 0x7f)
		{
			uint32 flags = ((cmd & 1) != 0 ? Raw : 0U) | ((cmd & 2) != 0 ? Alpha : 0U) | ((cmd & 4) != 0 ? Texture : 0U);
			RectangleOp(flags);
			return;
		}
	}
}
