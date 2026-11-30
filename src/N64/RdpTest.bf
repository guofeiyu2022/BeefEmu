// Unit tests of the RDP renderer (run with N64_RDP_TEST=1 and any --test N). Expected values are derived by hand from the
// ParaLLEl-RDP shader logic (see the comment at each check), not by running the renderer.
using System;

namespace BeefEmu.N64;

static class RdpTest
{
	static RdpRenderer sR;
	static uint32* sRam;
	static uint8* sHidden;
	static int sPass, sFail;
	const uint32 RamSize = 8 * 1024 * 1024;

	static void Check(bool cond, StringView what)
	{
		if (cond) sPass++;
		else
		{
			sFail++;
			Console.WriteLine($"  FAIL: {what}");
		}
	}

	static void CheckEq(uint32 got, uint32 want, StringView what)
	{
		if (got == want) sPass++;
		else
		{
			sFail++;
			Console.WriteLine($"  FAIL: {what}: got {got:X8}, expected {want:X8}");
		}
	}

	// ---- helpers ----
	static void Cmd(uint32 hi, uint32 lo)
	{
		uint32[2] w = .(hi, lo);
		sR.Execute(&w[0], hi >> 24 & 0x3f);
	}

	static void Cmd4(uint32 w0, uint32 w1, uint32 w2, uint32 w3)
	{
		uint32[4] w = .(w0, w1, w2, w3);
		sR.Execute(&w[0], w0 >> 24 & 0x3f);
	}

	static uint32 Half(uint32 addr) => (sRam[addr >> 2] >> (16 - 8 * (int32)(addr & 2))) & 0xffff;
	static void SetHalf(uint32 addr, uint32 v)
	{
		let shift = 16 - 8 * (int32)(addr & 2);
		sRam[addr >> 2] = (sRam[addr >> 2] & ~(0xffffU << shift)) | (v << shift);
	}
	static uint32 Byte(uint32 addr) => (sRam[addr >> 2] >> (24 - 8 * (int32)(addr & 3))) & 0xff;
	static void SetByte(uint32 addr, uint32 v)
	{
		let shift = 24 - 8 * (int32)(addr & 3);
		sRam[addr >> 2] = (sRam[addr >> 2] & ~(0xffU << shift)) | (v << shift);
	}

	static void Clear()
	{
		for (int i < (int)(RamSize / 4)) sRam[i] = 0;
		for (int i < (int)(RamSize / 2)) sHidden[i] = 0;
		sR.Reset();
		sR.SetRdram(sRam, sHidden, RamSize);
	}

	static void SetColorImage(uint32 fmt, uint32 size, uint32 width, uint32 addr)
	{
		Cmd(0x3f000000 | fmt << 21 | size << 19 | (width - 1), addr);
	}

	static void SetScissor(uint32 x0, uint32 y0, uint32 x1, uint32 y1)
	{
		Cmd(0x2d000000 | (x0 * 4) << 12 | (y0 * 4), (x1 * 4) << 12 | (y1 * 4));
	}

	// other modes: cycle type (0 1-cycle, 1 2-cycle, 2 copy, 3 fill), no dither, blend: 1a/1b/2a/2b given per cycle
	static void SetOtherModes(uint32 cycle, uint32 extraHi, uint32 lo)
	{
		Cmd(0x2f000000 | cycle << 20 | 0xf0 | extraHi, lo);
	}

	// color combiner. rgb: [muladd, mulsub, mul, add], alpha: [muladd, mulsub, mul, add], cycle1 and cycle0
	static void SetCombine(int32[4] rgb0, int32[4] a0, int32[4] rgb1, int32[4] a1)
	{
		uint32 w0 = 0x3c000000;
		uint32 w1 = 0;
		w0 |= (uint32)rgb0[0] << 20 | (uint32)rgb0[2] << 15 | (uint32)a0[0] << 12 | (uint32)a0[2] << 9 | (uint32)rgb1[0] << 5 | (uint32)rgb1[2];
		w1 |= (uint32)rgb0[1] << 28 | (uint32)rgb0[3] << 15 | (uint32)a0[1] << 12 | (uint32)a0[3] << 9 |
			(uint32)rgb1[1] << 24 | (uint32)rgb1[3] << 6 | (uint32)a1[0] << 21 | (uint32)a1[1] << 3 | (uint32)a1[2] << 18 | (uint32)a1[3];
		Cmd(w0, w1);
	}

	// ---- tests ----
	static void TestLuts()
	{
		Console.WriteLine("LUT contents");
		// values taken independently from luts.hpp with a PowerShell parse
		uint32 sum = 0;
		for (int i < 32768) sum += RdpLutData.BlenderLut[i];
		CheckEq(sum, 3579733, "blender LUT checksum");
		for (int i = 1; i < 8; i++) CheckEq(RdpLutData.BlenderLut[2048 + i], (uint32)i, "blender LUT identity row (blend_sum 1)");
		CheckEq(RdpLutData.BlenderLut[4660], 26, "blender LUT[4660]");
		CheckEq(RdpLutData.BlenderLut[9029], 209, "blender LUT[9029]");
		CheckEq(RdpLutData.BlenderLut[32767], 170, "blender LUT[32767]");
		CheckEq(RdpLutData.BlenderLut[0], 0, "blender LUT[0]");

		// perspective divide: s = 0x100, w = 0x4000: shift = 0, table[0] = 0x4000, prod = 0x100 * 0x4000 >> 13 = 0x200
		int32 so, to;
		bool ov = false;
		RdpRenderer.PerspectiveDivide(0x100, -0x80, 0x4000, ref ov, out so, out to);
		CheckEq((uint32)so, 0x200, "perspective s");
		CheckEq((uint32)to, (uint32)-0x100, "perspective t");
		Check(!ov, "perspective no overflow");
		// w <= 0 saturates
		ov = false;
		RdpRenderer.PerspectiveDivide(1, 1, 0, ref ov, out so, out to);
		CheckEq((uint32)so, 0x7fff, "perspective w=0");
		Check(ov, "perspective overflow flag");

		// z compression round trips: z_compress(0) -> exponent 0; z_decompress of (exp << 11 | m)
		CheckEq((uint32)RdpC.ZCompress(0), 0, "z_compress(0)");
		CheckEq((uint32)RdpC.ZDecompress(0), 0, "z_decompress(0)");
		// exponent 1: base = 0x40000 - 0x20000 = 0x20000, shift = 5: (1<<11)|3 -> 0x20000 + (3 << 5)
		CheckEq((uint32)RdpC.ZDecompress(0x800 | 3), 0x20000 + 96, "z_decompress exp 1");
		CheckEq((uint32)RdpC.ZCompress(0x20000 + 96), 0x803, "z_compress exp 1");
		// findMSB / findLSB
		CheckEq((uint32)RdpC.FindMsb(0), 0xffffffff, "findMSB(0)");
		CheckEq((uint32)RdpC.FindMsb(0x8000), 15, "findMSB(0x8000)");
		CheckEq((uint32)RdpC.FindLsb(0x80), 7, "findLSB(0x80)");
		CheckEq((uint32)RdpC.Sext(0x1ff, 9), 0xffffffff, "sext9(0x1ff)");
		CheckEq((uint32)RdpC.Clamp9(0x100), 0xff, "clamp9(0x100) overshoot -> 0xff");
		CheckEq((uint32)RdpC.Clamp9(0x180), 0, "clamp9(0x180) = -128 -> 0");
	}

	static void TestFill()
	{
		Console.WriteLine("fill rectangle (5551)");
		Clear();
		SetColorImage(0, 2, 64, 0x100000);
		SetScissor(0, 0, 64, 64);
		SetOtherModes(3, 0, 0);
		// even pixel: upper half-word of the fill color, odd: lower
		Cmd(0x37000000, 0xf80107c1);
		// rect xh,yh = (4,4) px, xl,yl = (11,11) px  (10.2 coordinates; fill mode is inclusive: columns/rows 4..11)
		Cmd(0x36000000 | (11 * 4) << 12 | (11 * 4), (4 * 4) << 12 | (4 * 4));
		CheckEq(Half(0x100000 + 2 * (4 * 64 + 4)), 0xf801, "even pixel (4,4) = F801");
		CheckEq(Half(0x100000 + 2 * (4 * 64 + 5)), 0x07c1, "odd pixel (5,4) = 07C1");
		CheckEq(Half(0x100000 + 2 * (11 * 64 + 10)), 0xf801, "(10,11) inside");
		CheckEq(Half(0x100000 + 2 * (11 * 64 + 11)), 0x07c1, "(11,11) inside (inclusive right edge)");
		CheckEq(Half(0x100000 + 2 * (11 * 64 + 12)), 0, "(12,11) outside");
		CheckEq(Half(0x100000 + 2 * (12 * 64 + 4)), 0, "(4,12) outside");
		CheckEq(Half(0x100000 + 2 * (3 * 64 + 4)), 0, "(4,3) outside");
		CheckEq(Half(0x100000 + 2 * (4 * 64 + 3)), 0, "(3,4) outside");
		// fill mode writes hidden coverage bits derived from the color LSB: (col & 1) * 0xe0 -> cov 7 -> hidden 3
		CheckEq(sHidden[0x100000 / 2 + 4 * 64 + 4], 3, "hidden coverage of filled pixel");

		Console.WriteLine("fill rectangle (8888)");
		Clear();
		SetColorImage(0, 3, 32, 0x100000);
		SetScissor(0, 0, 32, 32);
		SetOtherModes(3, 0, 0);
		Cmd(0x37000000, 0x11223344);
		Cmd(0x36000000 | (3 * 4) << 12 | (3 * 4), (1 * 4) << 12 | (1 * 4));
		CheckEq(sRam[(0x100000 >> 2) + 1 * 32 + 1], 0x11223344, "8888 fill (1,1)");
		CheckEq(sRam[(0x100000 >> 2) + 3 * 32 + 3], 0x11223344, "8888 fill (3,3)");
		CheckEq(sRam[(0x100000 >> 2) + 3 * 32 + 4], 0, "8888 fill (4,3) outside");
		// scissor clips: scissor to x < 3 px
		Clear();
		SetColorImage(0, 3, 32, 0x100000);
		SetScissor(0, 0, 3, 32);
		SetOtherModes(3, 0, 0);
		Cmd(0x37000000, 0xaabbccdd);
		Cmd(0x36000000 | (8 * 4) << 12 | (8 * 4), 0);
		CheckEq(sRam[(0x100000 >> 2) + 2], 0xaabbccdd, "scissor: x=2 drawn");
		CheckEq(sRam[(0x100000 >> 2) + 4], 0, "scissor: x=4 clipped");
	}

	static void TestShadedTriangle()
	{
		Console.WriteLine("flat shaded triangle (5551, 1 cycle)");
		Clear();
		SetColorImage(0, 2, 64, 0x100000);
		SetScissor(0, 0, 64, 64);
		// 1 cycle, blend: P * 1 + M * 0 -> pixel color. blender modes all zero: 1a=pixel, 1b=pixel alpha, 2a=pixel, 2b=1-a
		SetOtherModes(0, 0, 0);
		// combine: color = SHADE (rgb add = shade (4), others zero), alpha = shade alpha
		SetCombine(.(8, 8, 16, 4), .(7, 7, 7, 4), .(8, 8, 16, 4), .(7, 7, 7, 4));
		// triangle: major edge vertical at x = 10 (left), apex (10,8) -> (40,40). lmajor = 1 (flip).
		uint32 yh = 8 * 4;
		uint32 ym = 40 * 4;
		uint32 yl = 40 * 4;
		uint32[32] w = default;
		w[0] = 0x0c000000 | 1 << 23 | yl;
		w[1] = ym << 16 | yh;
		w[2] = 10 << 16;          // xl (unused: L edge is horizontal)
		w[3] = 0;
		w[4] = 10 << 16;          // xh
		w[5] = 0;                 // dxhdy = 0 (vertical)
		w[6] = 10 << 16;          // xm
		w[7] = 0xf000;            // dxmdy: 30 px over 32 lines (16.16 per scanline)
		// shade: r = 255, g = 0, b = 0, a = 255; all derivatives 0
		w[8] = (255 << 16) | 0;    // r.i, g.i
		w[9] = 255;                // b.i (high half) = 0, a.i (low half) = 255
		sR.Execute(&w[0], 0x0c);
		CheckEq(Half(0x100000 + 2 * (30 * 64 + 10)), 0xf801, "(10,30) on the left edge is covered");
		CheckEq(Half(0x100000 + 2 * (30 * 64 + 9)), 0, "(9,30) outside");
		CheckEq(Half(0x100000 + 2 * (30 * 64 + 15)), 0xf801, "(15,30) inside");
		CheckEq(Half(0x100000 + 2 * (20 * 64 + 30)), 0, "(30,20) outside (hypotenuse at x=21.25)");
		CheckEq(Half(0x100000 + 2 * (38 * 64 + 12)), 0xf801, "(12,38) inside");
		CheckEq(Half(0x100000 + 2 * (38 * 64 + 39)), 0, "(39,38) outside (hypotenuse at x=38.1)");
		CheckEq(Half(0x100000 + 2 * (6 * 64 + 12)), 0, "above the apex");
		CheckEq(Half(0x100000 + 2 * (41 * 64 + 12)), 0, "below the base");
	}

	// A flat triangle with a constant Z (0x09 = fill + z-buffer): vertical major edge at x = 10 from y = 8 to 40
	static void FlatZTriangle(uint32 z32)
	{
		uint32 yh = 8 * 4;
		uint32 ym = 40 * 4;
		uint32[12] w = default;
		w[0] = 0x09000000 | 1 << 23 | ym;
		w[1] = ym << 16 | yh;
		w[2] = 10 << 16;
		w[4] = 10 << 16;
		w[6] = 10 << 16;
		w[7] = 0xf000;
		w[8] = z32;       // z, dzdx = dzde = dzdy = 0
		sR.Execute(&w[0], 0x09);
	}

	static void TestDepth()
	{
		Console.WriteLine("z-buffer: compare, compression, write-back");
		Clear();
		SetColorImage(0, 2, 64, 0x100000);
		Cmd(0x3e000000, 0x120000);
		SetScissor(0, 0, 64, 64);
		// memory depth = far plane: z = 0x3ffff -> compressed 0x3fff, dz 0 -> halfword 0xfffc
		for (uint32 i < 64 * 64) SetHalf(0x120000 + 2 * i, 0xfffc);
		// 1 cycle, z compare + z update (opaque mode), combiner: color = PRIM
		SetOtherModes(0, 0, 3 << 4);
		SetCombine(.(8, 8, 16, 3), .(7, 7, 7, 3), .(8, 8, 16, 3), .(7, 7, 7, 3));
		Cmd(0x3a000000, 0x00ff00ff);                   // green
		FlatZTriangle(0x20000000);                     // 18 bit z = 0x20000000 >> 13 = 0x10000
		// z_compress(0x10000): inv_z = 0x2ffff, MSB 17 -> exponent 0, mantissa = (0x10000 >> 6) & 0x7ff = 0x400
		// dz = 1 -> dz_compressed 0: halfword = (0x400 << 2) | (0 >> 2) = 0x1000
		uint32 pxColor = 0x100000 + 2 * (30 * 64 + 15);
		uint32 pxDepth = 0x120000 + 2 * (30 * 64 + 15);
		CheckEq(Half(pxColor), 0x07c1, "first triangle drawn (green)");
		CheckEq(Half(pxDepth), 0x1000, "depth written as compressed z");
		CheckEq(sHidden[pxDepth / 2], 0, "hidden dz bits");
		// farther triangle (z = 0x18000): memory_z = 0x10000, memory_dz -> 16, combined_dz = 16 << 3 = 128
		// opaque, coverage overflow (8 + 7 >= 8): pass only if z < memory_z -> rejected
		Cmd(0x3a000000, 0xff0000ff);                   // red
		FlatZTriangle(0x30000000);
		CheckEq(Half(pxColor), 0x07c1, "farther triangle rejected");
		CheckEq(Half(pxDepth), 0x1000, "depth unchanged by rejected triangle");
		// nearer triangle (z = 0x8000): passes; z_compress(0x8000): inv_z = 0x37fff -> exponent 0, mantissa 0x200 -> 0x800
		Cmd(0x3a000000, 0x0000ffff);                   // blue
		FlatZTriangle(0x10000000);
		CheckEq(Half(pxColor), 0x003f, "nearer triangle drawn (blue)");
		CheckEq(Half(pxDepth), 0x0800, "depth updated to nearer z");
		// outside the triangle nothing changed
		CheckEq(Half(0x120000 + 2 * (30 * 64 + 9)), 0xfffc, "depth outside the triangle untouched");
	}

	static void TestDitherAndBlend()
	{
		Console.WriteLine("RGB dither (magic square) and force blend");
		Clear();
		SetColorImage(0, 3, 32, 0x100000);
		SetScissor(0, 0, 32, 32);
		// 1 cycle, RGB dither = magic square (mode 0), alpha dither off (mode 3): w0 bits 7:4 = 0b0011
		Cmd(0x2f000000 | 0 << 20 | 0x30, 0);
		SetCombine(.(8, 8, 16, 3), .(7, 7, 7, 3), .(8, 8, 16, 3), .(7, 7, 7, 3));
		Cmd(0x3a000000, 0x838383ff);
		Cmd4(0x24000000 | (12 * 4) << 12 | (12 * 4), 0 << 24 | (8 * 4) << 12 | (8 * 4), 0, 0);
		// rgb_dither(0x83, d): d = magic square value; 0x83 & 7 = 3; when d < 3 the color is rounded up to (0x83 & 0xf8) + 8 = 0x88
		uint8[16] magic = .(0, 6, 1, 7, 4, 2, 5, 3, 3, 5, 2, 4, 7, 1, 6, 0);
		bool ok = true;
		for (uint32 y = 8; y < 12; y++)
		{
			for (uint32 x = 8; x < 12; x++)
			{
				uint32 d = magic[(y & 3) * 4 + (x & 3)];
				uint32 c = d < 3 ? 0x88 : 0x83;
				uint32 want = (c << 24) | (c << 16) | (c << 8) | 0xe0;
				uint32 got = sRam[(0x100000 >> 2) + y * 32 + x];
				if (got != want && ok) { ok = false; CheckEq(got, want, scope $"dither at ({x},{y})"); }
			}
		}
		if (ok) sPass++;

		// force blend: pixel * a + memory * (1 - a), a = 0x80: a0 = 16, a1 = 15 + 1 -> (P + M) / 2 per channel
		Clear();
		for (int i < 32 * 32) sRam[(0x100000 >> 2) + i] = 0x204060e0;
		SetColorImage(0, 3, 32, 0x100000);
		SetScissor(0, 0, 32, 32);
		Cmd(0x2f000000 | 0 << 20 | 0xf0, (1 << 22) | (1 << 14) | (1 << 6));   // 2a = memory color, force blend, image read
		SetCombine(.(8, 8, 16, 3), .(7, 7, 7, 3), .(8, 8, 16, 3), .(7, 7, 7, 3));
		Cmd(0x3a000000, 0xc08040 << 8 | 0x80);        // prim = (0xc0, 0x80, 0x40, 0x80)
		Cmd4(0x24000000 | (12 * 4) << 12 | (12 * 4), 0 << 24 | (8 * 4) << 12 | (8 * 4), 0, 0);
		CheckEq(sRam[(0x100000 >> 2) + 10 * 32 + 10], 0x706050e0, "blend (P*16 + M*16) >> 5: (0xc0+0x20)/2, (0x80+0x40)/2, (0x40+0x60)/2");
		CheckEq(sRam[(0x100000 >> 2) + 2 * 32 + 2], 0x204060e0, "pixel outside the rect untouched");
	}

	// textured triangle, texel (x - 10, y - 8) at pixel (x, y); with perspective: W = 0x4000 doubles S/T, so the gradient is halved
	static void TestTexturedTriangle()
	{
		Console.WriteLine("textured triangle (RGBA16, point sampled, with and without perspective)");
		for (int32 persp = 0; persp < 2; persp++)
		{
			Clear();
			for (uint32 y < 8)
				for (uint32 x < 8)
					SetHalf(0x200000 + 2 * (y * 8 + x), ((x * 4 + 1) << 11) | ((y * 4 + 2) << 6) | (((x + y) & 31) << 1) | (x & 1));
			SetColorImage(0, 2, 64, 0x100000);
			SetScissor(0, 0, 64, 64);
			Cmd(0x3d000000 | 0 << 21 | 2 << 19 | 7, 0x200000);
			Cmd(0x35000000 | 0 << 21 | 2 << 19 | 2 << 9 | 0, 0);
			Cmd(0x34000000, (7 * 4) << 12 | (7 * 4));
			Cmd(0x32000000, (7 * 4) << 12 | (7 * 4));
			SetOtherModes(0, 0xc00 | (persp != 0 ? 1 << 19 : 0), 0);
			SetCombine(.(8, 8, 16, 1), .(7, 7, 7, 1), .(8, 8, 16, 1), .(7, 7, 7, 1));

			uint32 yh = 8 * 4;
			uint32 ym = 40 * 4;
			uint32[24] w = default;
			w[0] = 0x0a000000 | 1 << 23 | ym;
			w[1] = ym << 16 | yh;
			w[2] = 10 << 16;
			w[4] = 10 << 16;
			w[6] = 10 << 16;
			w[7] = 0xf000;
			// texture block (words 8..23): s, t, w, dsdx, dtdx, dwdx, dsde, dtde, dwde, dsdy, dtdy, dwdy (integer halves in
			// words 0..3 of each group, fractions in words 4..7)
			uint32 step = persp != 0 ? 16 : 32;
			w[8] = 0;                       // s.i, t.i
			w[9] = (persp != 0 ? 0x4000U : 0x7fffU) << 16; // w.i
			w[10] = step << 16;             // dsdx.i, dtdx.i
			w[12] = 0;                      // dsde.i, dtde.i = (0, step)  (words 8+4: group "de")
			w[16] = 0 << 16 | step;         // dsde.i = 0, dtde.i = step
			w[18] = 0 << 16 | step;         // dsdy.i = 0, dtdy.i = step
			sR.Execute(&w[0], 0x0a);
			bool ok = true;
			for (uint32 py = 10; py < 30; py += 3)
			{
				for (uint32 px = 12; px < 24; px += 2)
				{
					// right edge at 10 + (py - 8) * 30/32; stay clear of it
					if (px + 2 > 10 + (py - 8) * 30 / 32) continue;
					uint32 tx = px - 10, ty = py - 8;
					if (tx > 7 || ty > 7) continue;
					uint32 texel = ((tx * 4 + 1) << 11) | ((ty * 4 + 2) << 6) | (((tx + ty) & 31) << 1) | (tx & 1);
					uint32 got = Half(0x100000 + 2 * (py * 64 + px));
					if (got != ((texel & 0xfffe) | 1) && ok)
					{
						ok = false;
						CheckEq(got, (texel & 0xfffe) | 1, scope $"triangle texel at ({px},{py}) persp={persp}");
					}
				}
			}
			if (ok) sPass++;
		}
	}

	static void TestTexture()
	{
		Console.WriteLine("RGBA16 texture rectangle through TMEM");
		Clear();
		Clear();
		for (uint32 y < 8)
			for (uint32 x < 8)
				SetHalf(0x200000 + 2 * (y * 8 + x), ((x * 4 + 1) << 11) | ((y * 4 + 2) << 6) | (((x + y) & 31) << 1) | (x & 1));
		SetColorImage(0, 2, 64, 0x100000);
		SetScissor(0, 0, 64, 64);
		Cmd(0x3d000000 | 0 << 21 | 2 << 19 | 7, 0x200000);
		Cmd(0x35000000 | 0 << 21 | 2 << 19 | 2 << 9 | 0, 0);
		Cmd(0x34000000 | 0 << 12 | 0, 0 << 24 | (7 * 4) << 12 | (7 * 4));
		Cmd(0x32000000 | 0 << 12 | 0, 0 << 24 | (7 * 4) << 12 | (7 * 4));
		SetOtherModes(0, 0xc00, 0); // G_TC_FILT: bilerp bits 11,10 (otherwise the texel goes through the YUV convert unit)
		SetCombine(.(8, 8, 16, 1), .(7, 7, 7, 1), .(8, 8, 16, 1), .(7, 7, 7, 1));
		Cmd4(0x24000000 | (24 * 4) << 12 | (24 * 4), 0 << 24 | (16 * 4) << 12 | (16 * 4), 0, (1 << 10) << 16 | (1 << 10));
		// 1:1 mapping: pixel (16+i, 16+j) = texel (i, j), 5551 word = (texel & 0xfffe) | 1 (coverage LSB)
		for (uint32 j < 8)
		{
			for (uint32 i < 8)
			{
				uint32 texel = ((i * 4 + 1) << 11) | ((j * 4 + 2) << 6) | (((i + j) & 31) << 1) | (i & 1);
				uint32 got = Half(0x100000 + 2 * ((16 + j) * 64 + 16 + i));
				if (got != ((texel & 0xfffe) | 1))
				{
					CheckEq(got, (texel & 0xfffe) | 1, scope $"texel ({i},{j})");
					return;
				}
			}
		}
		sPass++;
		CheckEq(Half(0x100000 + 2 * (16 * 64 + 24)), 0, "pixel right of the rect untouched");
		CheckEq(Half(0x100000 + 2 * (24 * 64 + 16)), 0, "pixel below the rect untouched");
		// TMEM word check: tile 0 at tmem 0, line 2 qwords: texel (x,y) at byte y*16 + 2x, row parity swaps 32-bit words
		// shader layout: tmem16[index ^ 1 ^ ((y & 1) << 1)] where index = (y*16 + 2x) >> 1
		uint16* tmem16 = (uint16*)sR.mTmemWords;
		for (uint32 y < 8)
		{
			for (uint32 x < 8)
			{
				uint32 idx = (y * 16 + 2 * x) >> 1;
				idx ^= (y & 1) << 1;
				idx ^= 1;
				uint32 texel = ((x * 4 + 1) << 11) | ((y * 4 + 2) << 6) | (((x + y) & 31) << 1) | (x & 1);
				if (tmem16[idx] != texel) { CheckEq(tmem16[idx], texel, scope $"tmem texel ({x},{y})"); return; }
			}
		}
		sPass++;
	}

	static void TestCopyAndTlut()
	{
		Console.WriteLine("copy mode and CI8 + TLUT");
		Clear();
		// palette at 0x300000: 256 RGBA16 entries; entry i = (i << 8) | 1 (r5 = i>>3, alpha 1)
		for (uint32 i < 256) SetHalf(0x300000 + 2 * i, (i << 8) | 1);
		// 8x1 CI8 texture at 0x200000: index = 10 * x
		for (uint32 x < 8) SetByte(0x200000 + x, 10 * x);

		SetColorImage(0, 2, 64, 0x100000);
		SetScissor(0, 0, 64, 64);
		// load TLUT: texture image RGBA16 width 256 at the palette; tile 1: 4bpp, tmem 0x800 (address field 0x100)
		Cmd(0x3d000000 | 0 << 21 | 2 << 19 | 255, 0x300000);
		Cmd(0x35000000 | 0 << 21 | 0 << 19 | 0x100, 1 << 24);   // tile 1, size 0 (4 bpp): tmem addr 0x100 qwords
		Cmd(0x30000000, 1 << 24 | (255 * 4) << 12);               // load TLUT tile 1: s 0..255
		// the 256 palette entries are replicated to 4 banks: tmem16[0x400 + 4*i + k] for k in 0..3
		uint16* tmem16 = (uint16*)sR.mTmemWords;
		bool ok = true;
		for (uint32 i < 256)
		{
			uint32 expect = (i << 8) | 1;
			uint32 got = tmem16[(0x400 + 4 * i) ^ 1];
			if (got != expect) { ok = false; CheckEq(got, expect, scope $"tlut entry {i}"); break; }
		}
		if (ok) sPass++;

		// CI8 texture: texture image CI 8bpp width 8; tile 0 CI 8bpp line 1 qword, load tile
		Cmd(0x3d000000 | 2 << 21 | 1 << 19 | 7, 0x200000);
		Cmd(0x35000000 | 2 << 21 | 1 << 19 | 1 << 9, 0);
		Cmd(0x34000000, 0 << 24 | (7 * 4) << 12 | (0 * 4));
		Cmd(0x32000000, 0 << 24 | (7 * 4) << 12 | (0 * 4));
		// 1 cycle with TLUT (other modes bit 15): combine = texel0
		SetOtherModes(0, (1 << 15) | 0xc00, 0);
		SetCombine(.(8, 8, 16, 1), .(7, 7, 7, 1), .(8, 8, 16, 1), .(7, 7, 7, 1));
		Cmd4(0x24000000 | (8 * 4) << 12 | (9 * 4), 0 << 24 | (0 * 4) << 12 | (8 * 4), 0, (1 << 10) << 16 | (1 << 10));
		// texel (x, 0) = palette[10 * x] = ((10x) << 8) | 1 -> 5551 word: r5 = (10x) >> 3, plus the g/b/alpha bits
		for (uint32 x < 8)
		{
			uint32 pal = ((10 * x) << 8) | 1;
			// convert_rgba16: expand to 8 bits then 5551 keeps the top 5 bits of each channel again
			uint32 rr = (pal >> 11) & 31, g = (pal >> 6) & 31, b = (pal >> 1) & 31;
			uint32 want = (rr << 11) | (g << 6) | (b << 1) | 1;
			CheckEq(Half(0x100000 + 2 * (8 * 64 + x)), want, scope $"CI8 TLUT pixel {x}");
		}

		// copy mode: 16bpp RGBA texture copied 1:1 (4 pixels per 64-bit word)
		Clear();
		for (uint32 i < 16) SetHalf(0x200000 + 2 * i, ((i * 0x1111) & 0xffff) | 1);
		SetColorImage(0, 2, 64, 0x100000);
		SetScissor(0, 0, 64, 64);
		Cmd(0x3d000000 | 0 << 21 | 2 << 19 | 15, 0x200000);
		Cmd(0x35000000 | 0 << 21 | 2 << 19 | 4 << 9, 0);
		Cmd(0x34000000, 0 << 24 | (15 * 4) << 12 | 0);
		Cmd(0x32000000, 0 << 24 | (15 * 4) << 12 | 0);
		SetOtherModes(2, 0, 0);
		// copy rect (8..23, 8..8): dsdx = 4 << 10 in copy mode (4 texels per 4 pixels... 1 texel per pixel -> 4.0)
		Cmd4(0x24000000 | (23 * 4) << 12 | (8 * 4), 0 << 24 | (8 * 4) << 12 | (8 * 4), 0, (4 << 10) << 16 | (1 << 10));
		for (uint32 i < 16)
			CheckEq(Half(0x100000 + 2 * (8 * 64 + 8 + i)), ((i * 0x1111) & 0xffff) | 1, scope $"copy pixel {i}");
		CheckEq(Half(0x100000 + 2 * (8 * 64 + 24)), 0, "copy: pixel beyond the rect");
	}

	static void TestTwoCycle()
	{
		Console.WriteLine("2-cycle combiner");
		Clear();
		SetColorImage(0, 3, 32, 0x100000);
		SetScissor(0, 0, 32, 32);
		// 2 cycle: cycle0 color = (PRIM - ENV) * SHADE_ALPHA + ENV ... use constants only (no shade attributes: shade = 0)
		// cycle0: (prim - env) * prim_alpha_as_mul(10) + env ; cycle1: (combined - 0) * 1(combined mul = 0 -> use ONE? no): combined
		// cycle1 rgb = (A=combined(0), B=zero(8), C=zero(16)) + D=combined(0) -> passes through.
		Cmd(0x39000000, 0);                    // blend color
		Cmd(0x3a000000, 0x80c04020);           // prim color = (0x80, 0xc0, 0x40, 0x20)
		Cmd(0x3b000000, 0x10305070);           // env color = (0x10, 0x30, 0x50, 0x70)
		// blender (2 cycle): cycle0: 1a=pixel,1b=pixel alpha, 2a=pixel, 2b=1-a ; cycle1 same (writes pixel color when !blend_en)
		SetOtherModes(1, 0, 0);
		// cycle0 rgb: muladd = PRIM (3), mulsub = ENV (5), mul = PRIM_ALPHA (10), add = ENV (5)
		// cycle0 alpha: muladd = PRIM alpha (3), mulsub = ENV alpha (5), mul = ENV alpha (5), add = ENV alpha(5)
		// cycle1 rgb: (COMBINED - ZERO) * ONE?  -> a = combined (0), b = zero (8), c = zero (16), d = combined (0)
		// cycle1 alpha: combined (0), zero (7), zero (7), combined (0)
		SetCombine(.(3, 5, 10, 5), .(3, 5, 5, 5), .(0, 8, 16, 0), .(0, 7, 7, 0));
		// fill rect covers via a shaded-less triangle: use a texture rect with no texture needed: rect (4,4)-(12,12)
		Cmd4(0x24000000 | (12 * 4) << 12 | (12 * 4), 0 << 24 | (4 * 4) << 12 | (4 * 4), 0, 0);
		// expected (shader math): c = (a - b) * mul(9-bit) + 0x80 >> 8 + d. a=0x80, b=0x10, mul = prim alpha = 0x20
		//   r: ((0x80 - 0x10) * 0x20 + 0x80) >> 8 + 0x10 = (0xE00 + 0x80) >> 8 + 0x10 = 0xE + 0x10 = 0x1E
		//   g: a=0xc0, b=0x30 -> (0x90 * 0x20 + 0x80) >> 8 = (0x1200 + 0x80) >> 8 = 0x12; + 0x30 = 0x42
		//   b: a=0x40, b=0x50 -> (-0x10 * 0x20 + 0x80) >> 8 = (-0x200 + 0x80) >> 8 = -2 (floor of -1.5); + 0x50 = 0x4E
		// cycle 1 passes combined through (clamped): rgb = (0x1E, 0x42, 0x4E); 8888 word = r<<24|g<<16|b<<8|alpha
		// alpha: (0x20 - 0x70) * 0x70 + 0x80 >> 8 + 0x70 = (-0x50 * 0x70 + 0x80) >> 8 + 0x70 = (-0x2300 + 0x80) >> 8 = -0x22 (floor(-34.5)) ; + 0x70 = 0x4E
		//   -> alpha is used for coverage only (alpha_cvg_select off, cvg_times_alpha off): coverage 8 -> memory alpha 7<<5 = 0xe0
		uint32 pixel = sRam[(0x100000 >> 2) + 6 * 32 + 6];
		CheckEq(pixel >> 8, 0x1e424e, "2-cycle combiner rgb");
		CheckEq(pixel & 0xff, 0xe0, "2-cycle coverage alpha (7 << 5)");
	}

	// 16x4 texture formats, point sampled 1:1 into an 8888 framebuffer (exact 8-bit colors)
	static uint32 Rep3(uint32 v) => (v << 5) | (v << 2) | (v >> 1);

	static void TexExpected(int32 kind, uint32 x, uint32 y, out uint32 r, out uint32 g, out uint32 b)
	{
		switch (kind)
		{
		case 0: r = x * 16; g = y * 40; b = x * 8 + y;                       // RGBA32
		case 1: r = x * 16 + y; g = r; b = r;                                // IA16: intensity byte
		case 2: r = x * 16 + y * 3; g = r; b = r;                            // I8
		case 3: r = (x & 15) * 0x11; g = r; b = r;                           // IA8: intensity = high nibble
		case 4: r = ((x + y) & 15) * 0x11; g = r; b = r;                     // I4
		case 5: r = Rep3((((x * 2 + y) & 15) >> 1) & 7); g = r; b = r;       // IA4: iii a
		default:                                                             // CI4 + TLUT (RGBA16 palette)
			{
				uint32 e = (x + 2 * y) & 15;
				uint32 r5 = 2 * e, g5 = e, b5 = 31 - e;
				r = (r5 << 3) | (r5 >> 2); g = (g5 << 3) | (g5 >> 2); b = (b5 << 3) | (b5 >> 2);
			}
		}
	}

	static void TestTextureFormats()
	{
		Console.WriteLine("texture formats (16x4, point sampled, 8888 framebuffer)");
		StringView[7] names = .("RGBA32", "IA16", "I8", "IA8", "I4", "IA4", "CI4+TLUT");
		for (int32 iter < 14)
		{
			int32 kind = iter % 7;
			bool viaTriangle = iter >= 7;   // second pass: the same image drawn by a textured triangle instead of a rectangle
			Clear();
			uint32 tex = 0x200000;
			uint32 fmt, size, imageSize, imageWidth, line;
			switch (kind)
			{
			case 0: fmt = 0; size = 3; imageSize = 3; imageWidth = 16; line = 4;   // 64 bytes per row, 32 per TMEM half
			case 1: fmt = 3; size = 2; imageSize = 2; imageWidth = 16; line = 4;
			case 2: fmt = 4; size = 1; imageSize = 1; imageWidth = 16; line = 2;
			case 3: fmt = 3; size = 1; imageSize = 1; imageWidth = 16; line = 2;
			case 4: fmt = 4; size = 0; imageSize = 2; imageWidth = 4; line = 1;    // 4bpp tile loaded through a 16bpp image
			case 5: fmt = 3; size = 0; imageSize = 2; imageWidth = 4; line = 1;
			default: fmt = 2; size = 0; imageSize = 2; imageWidth = 4; line = 1;
			}

			for (uint32 y < 4)
			{
				for (uint32 x < 16)
				{
					uint32 r, g, b;
					switch (kind)
					{
					case 0:
						{
							TexExpected(0, x, y, out r, out g, out b);
							uint32 a = tex + y * 64 + x * 4;
							SetByte(a, r); SetByte(a + 1, g); SetByte(a + 2, b); SetByte(a + 3, 0x80);
						}
					case 1:
						{
							uint32 a = tex + y * 32 + x * 2;
							SetByte(a, x * 16 + y); SetByte(a + 1, y * 8);
						}
					case 2: SetByte(tex + y * 16 + x, x * 16 + y * 3);
					case 3: SetByte(tex + y * 16 + x, ((x & 15) << 4) | (y & 15));
					case 4, 5, 6:
						{
							uint32 n;
							if (kind == 4) n = (x + y) & 15;
							else if (kind == 5) n = (x * 2 + y) & 15;
							else n = (x + 2 * y) & 15;
							uint32 a = tex + y * 8 + x / 2;
							uint32 old = Byte(a);
							SetByte(a, (x & 1) == 0 ? ((old & 0x0f) | (n << 4)) : ((old & 0xf0) | n));
						}
					default:
					}
				}
			}
			if (kind == 6)
			{
				// 16-entry palette 0 at 0x300000 -> TMEM 0x800 (TLUT load, 16 colors)
				for (uint32 e < 16) SetHalf(0x300000 + 2 * e, ((2 * e) << 11) | (e << 6) | ((31 - e) << 1) | 1);
			}

			SetColorImage(0, 3, 32, 0x100000);
			SetScissor(0, 0, 32, 32);
			if (kind == 6)
			{
				Cmd(0x3d000000 | 0 << 21 | 2 << 19 | 15, 0x300000);
				Cmd(0x35000000 | 0 << 21 | 0 << 19 | 0x100, 1 << 24);
				Cmd(0x30000000, 1 << 24 | (15 * 4) << 12);
			}
			Cmd(0x3d000000 | fmt << 21 | imageSize << 19 | (imageWidth - 1), tex);
			if (size == 0)
			{
				// libultra's 4bpp path: tile 7 (16bpp, line 0) loads the data with LoadBlock, tile 0 (4bpp) renders it.
				// 16 texels * 4 rows = 16 16-bit units, one qword per row -> dxt = 2048
				Cmd(0x35000000 | fmt << 21 | 2 << 19 | 0 << 9 | 0, 7 << 24);
				Cmd(0x33000000, 7 << 24 | 15 << 12 | 2048);
				Cmd(0x35000000 | fmt << 21 | 0 << 19 | line << 9 | 0, 0);
			}
			else
			{
				Cmd(0x35000000 | fmt << 21 | size << 19 | line << 9, 0);
				Cmd(0x34000000, (imageWidth - 1) * 4 << 12 | 3 * 4);
			}
			Cmd(0x32000000, 15 * 4 << 12 | 3 * 4);
			SetOtherModes(0, 0xc00 | (kind == 6 ? 1 << 15 : 0), 0);
			SetCombine(.(8, 8, 16, 1), .(7, 7, 7, 1), .(8, 8, 16, 1), .(7, 7, 7, 1));
			if (!viaTriangle)
				Cmd4(0x24000000 | (20 * 4) << 12 | (8 * 4), 0 << 24 | (4 * 4) << 12 | (4 * 4), 0, (1 << 10) << 16 | (1 << 10));
			else
			{
				// triangle A=(4,3) B=(4,10) C=(300,10): major edge vertical at x = 4, right edge sweeping far to the right
				// (clipped by the scissor); S = 32 per pixel from x = 4, T = 32 per line with T(y = 4) = 0
				uint32[24] w = default;
				w[0] = 0x0a000000 | 1 << 23 | (10 * 4);
				w[1] = (10 * 4) << 16 | (3 * 4);
				w[2] = 4 << 16;
				w[4] = 4 << 16;
				w[6] = 4 << 16;
				w[7] = 2771273;             // 296 px over 7 lines in 16.16
				w[8] = 0xffe0;              // s.i = 0, t.i = -32 (line 3)
				w[9] = 0x7fff0000;
				w[10] = 32 << 16;           // dsdx.i = 32
				w[16] = 32;                 // dtde.i = 32
				w[18] = 32;                 // dtdy.i = 32
				sR.Execute(&w[0], 0x0a);
			}
			bool ok = true;
			for (uint32 y < 4)
			{
				for (uint32 x < 16)
				{
					uint32 r, g, b;
					TexExpected(kind, x, y, out r, out g, out b);
					uint32 want = (r << 24) | (g << 16) | (b << 8) | 0xe0;
					uint32 got = sRam[(0x100000 >> 2) + (4 + y) * 32 + 4 + x];
					if (got != want && ok)
					{
						ok = false;
						CheckEq(got, want, scope $"{names[kind]}{(viaTriangle ? " (triangle)" : "")} texel ({x},{y})");
					}
				}
			}
			if (ok) sPass++;
		}
	}

	// ---- differential test: optimized shading path vs. the reference path (random pipeline states) ----
	static uint32 sRng;
	static uint32 Rnd()
	{
		sRng ^= sRng << 13;
		sRng ^= sRng >> 17;
		sRng ^= sRng << 5;
		return sRng;
	}

	static uint32 RndRange(uint32 n) => Rnd() % n;

	static void RunRandomScenario(uint32 seed)
	{
		sRng = seed * 2654435761U + 12345;
		if (sRng == 0) sRng = 1;
		Clear();
		// random memory: color image at 0x100000, depth image at 0x120000, hidden bits, TMEM
		for (int i < 8192) sRam[(0x100000 >> 2) + i] = Rnd();
		for (int i < 4096) sRam[(0x120000 >> 2) + i] = Rnd() & 0xfffcfffc;
		for (int i < 4096) sHidden[(0x100000 >> 1) + i] = (uint8)(Rnd() & 3);
		for (int i < 4096) sHidden[(0x120000 >> 1) + i] = (uint8)(Rnd() & 3);
		for (int i < 1024) sR.mTmemWords[i] = Rnd();
		for (int i < 4096) sRam[(0x200000 >> 2) + i] = Rnd();

		uint32 fbSize = 1 + RndRange(3);
		SetColorImage(0, fbSize, 64, 0x100000);
		Cmd(0x3e000000, RndRange(4) == 0 ? 0x100000 : 0x120000);   // depth image (sometimes aliased with the color image)
		SetScissor(0, 0, 64, 64);

		for (uint32 t < 8)
		{
			uint32 fmt = RndRange(5), size = RndRange(4);
			Cmd(0x35000000 | fmt << 21 | size << 19 | (RndRange(8) + 1) << 9 | RndRange(256), t << 24 | RndRange(16) << 20 | RndRange(1 << 20) & 0x0ffc3fff & ~0x300000U);
			Cmd(0x32000000 | (RndRange(16) * 4) << 12 | (RndRange(16) * 4), t << 24 | (RndRange(48) * 4) << 12 | (RndRange(48) * 4));
		}
		Cmd(0x3a000000 | RndRange(1 << 13), Rnd());
		Cmd(0x3b000000, Rnd());
		Cmd(0x39000000, Rnd());
		Cmd(0x38000000, Rnd());
		Cmd(0x37000000, Rnd());
		Cmd(0x2c000000 | Rnd() & 0xffffff, Rnd());
		Cmd(0x2e000000, (RndRange(0x8000) << 16) | RndRange(0x100));

		for (int prim < 6)
		{
			// pipeline state: 1 or 2 cycle (or copy), everything else random (TLUT included)
			uint32 w0 = Rnd() & 0x00ffffff;
			uint32 cycle = RndRange(3) == 0 ? 0 : (RndRange(2) == 0 ? 1 : (RndRange(4) == 0 ? 2 : 0));
			Cmd(0x2f000000 | (cycle << 20) | (w0 & ~(3U << 20)), Rnd());
			Cmd(0x3c000000 | (Rnd() & 0x00ffffff), Rnd());

			if (prim % 2 == 0)
			{
				uint32 x0 = RndRange(48), y0 = RndRange(48);
				uint32 x1 = x0 + 1 + RndRange(16), y1 = y0 + 1 + RndRange(16);
				uint32 tile = RndRange(8);
				uint32 s = Rnd() & 0xffff0000 | RndRange(0x10000);
				uint32 dsdx = RndRange(0x4000) - 0x2000, dtdy = RndRange(0x4000) - 0x2000;
				bool flip = RndRange(4) == 0;
				Cmd4((flip ? 0x25000000U : 0x24000000U) | (x1 * 4) << 12 | (y1 * 4), tile << 24 | (x0 * 4) << 12 | (y0 * 4), s & 0xffe0ffe0,
					(dsdx & 0xffff) << 16 | (dtdy & 0xffff));
			}
			else
			{
				uint32[44] w = default;
				uint32 y0 = RndRange(40) * 4 + RndRange(4), ym = y0 + RndRange(80), yl = ym + RndRange(80);
				w[0] = 0x0f000000 | RndRange(2) << 23 | RndRange(8) << 16 | RndRange(2) << 19 | yl;
				w[1] = ym << 16 | y0;
				w[2] = RndRange(64 << 16);
				w[3] = RndRange(0x8000) - 0x4000 << 3;
				w[4] = RndRange(64 << 16);
				w[5] = RndRange(0x8000) - 0x4000 << 3;
				w[6] = RndRange(64 << 16);
				w[7] = RndRange(0x8000) - 0x4000 << 3;
				for (int k = 8; k < 24; k++) w[k] = Rnd() & (k < 12 ? 0x00ff00ffU : 0xffffffffU) & ((k >= 12 && k < 16) ? 0xffffU | (RndRange(2) << 31) : 0xffffffffU);
				for (int k = 8; k < 16; k++) w[k] = Rnd() & 0x7fff7fff & ((k % 2 == 1) ? 0xffffffffU : 0xffffffffU);
				for (int k = 24; k < 40; k++) w[k] = Rnd() & 0x7fff7fff;
				w[24] = (w[24] & 0xffff0000) | (RndRange(1 << 15) << 16) & 0x7fff0000;
				w[25] = RndRange(0x7fff) << 16 | (w[25] & 0xffff);
				for (int k = 40; k < 44; k++) w[k] = Rnd() & 0x7fffffffU;
				sR.Execute(&w[0], 0x0f);
			}
		}
	}

	static void TestFastVsReference()
	{
		Console.WriteLine("optimized vs reference shading path (random states)");
		let size = 0x120000 + 0x4000 - 0x100000;
		let a = new uint32[size / 4]*;
		let ah = new uint8[size / 2]*;
		defer { delete a; delete ah; }
		int mismatches = 0;
		int64 totalPixels = 0;
		const int Iterations = 800;
		for (uint32 seed = 1; seed <= Iterations; seed++)
		{
			RdpRenderer.sReference = false;
			RunRandomScenario(seed);
			totalPixels += sR.mPixelsShaded;
			for (int i < size / 4) a[i] = sRam[(0x100000 >> 2) + i];
			for (int i < size / 2) ah[i] = sHidden[(0x100000 >> 1) + i];
			RdpRenderer.sReference = true;
			RunRandomScenario(seed);
			RdpRenderer.sReference = false;
			bool same = true;
			for (int i < size / 4) if (a[i] != sRam[(0x100000 >> 2) + i]) { same = false; if (mismatches < 5) Console.WriteLine($"    seed {seed}: word {i * 4:X} fast {a[i]:X8} ref {sRam[(0x100000 >> 2) + i]:X8}"); break; }
			if (same) for (int i < size / 2) if (ah[i] != sHidden[(0x100000 >> 1) + i]) { same = false; break; }
			if (!same) mismatches++;
		}
		Check(mismatches == 0, scope $"{mismatches} of {Iterations} random scenes differ between fast and reference path");
		if (mismatches == 0) Console.WriteLine($"  {Iterations} random scenes identical ({totalPixels} pixels shaded in total)");
	}

	// Throughput benchmark (N64_RDP_TEST=bench): nanoseconds per pixel for a few pipeline configurations.
	public static void Bench()
	{
		const int W = 320;
		const int H = 240;
		const int Pixels = W * H;

		// scene setup shared by all cases
		SetColorImage(0, 2, W, 0x100000);
		SetScissor(0, 0, W, H);
		Cmd(0x3d000000 | 0 << 21 | 2 << 19 | 31, 0x200000);       // 32x32 RGBA16
		for (uint32 i < 1024) SetHalf(0x200000 + 2 * i, (i * 0x1235) | 1);
		Cmd(0x35000000 | 0 << 21 | 2 << 19 | 8 << 9 | 0, 0);        // line = 8 qwords
		Cmd(0x34000000, 0 << 24 | (31 * 4) << 12 | (31 * 4));
		Cmd(0x32000000, 0 << 24 | (31 * 4) << 12 | (31 * 4));
		Cmd(0x3a000000, 0x80c04020);
		Cmd(0x3b000000, 0x10305070);

		// A: fill
		SetOtherModes(3, 0, 0);
		Cmd(0x37000000, 0x12341234);
		int64 us = 0;
		for (int i < 20) { let t0 = Internal.GetTickCountMicro(); Cmd(0x36000000 | ((W - 1) * 4) << 12 | ((H - 1) * 4), 0); us += Internal.GetTickCountMicro() - t0; }
		Console.WriteLine($"  fill rect:                         {us * 1000 / (20 * Pixels)} ns/pixel");

		// B: copy
		SetOtherModes(2, 0, 0);
		us = 0;
		for (int i < 20) { let t0 = Internal.GetTickCountMicro(); Cmd4(0x24000000 | ((W - 1) * 4) << 12 | ((H - 1) * 4), 0, 0, (4 << 10) << 16 | (1 << 10)); us += Internal.GetTickCountMicro() - t0; }
		Console.WriteLine($"  copy rect (wrapping 32x32 tile):   {us * 1000 / (20 * Pixels)} ns/pixel");

		// C: 1-cycle, texture * prim, point sampled
		SetOtherModes(0, 0xc00, 0);
		SetCombine(.(1, 8, 3, 8), .(7, 7, 7, 1), .(1, 8, 3, 8), .(7, 7, 7, 1));
		us = 0;
		for (int i < 20) { let t0 = Internal.GetTickCountMicro(); Cmd4(0x24000000 | (W * 4) << 12 | (H * 4), 0, 0, (1 << 10) << 16 | (1 << 10)); us += Internal.GetTickCountMicro() - t0; }
		Console.WriteLine($"  1-cycle texrect, point, tex*prim:  {us * 1000 / (20 * Pixels)} ns/pixel");

		// D: 1-cycle bilinear
		SetOtherModes(0, 0xc00 | 1 << 13, 0);
		us = 0;
		for (int i < 20) { let t0 = Internal.GetTickCountMicro(); Cmd4(0x24000000 | (W * 4) << 12 | (H * 4), 0, 0, (1 << 10) << 16 | (1 << 10)); us += Internal.GetTickCountMicro() - t0; }
		Console.WriteLine($"  1-cycle texrect, bilinear:         {us * 1000 / (20 * Pixels)} ns/pixel");

		// E: 2-cycle with blending (blend color fog-like) and bilinear
		SetOtherModes(1, 0xc00 | 1 << 13, 0x0c180000 | 1 << 14 | 1 << 6); // blend 1a=pixel 1b=shade alpha? + force blend + image read
		SetCombine(.(1, 8, 3, 8), .(7, 7, 7, 1), .(0, 8, 16, 0), .(0, 7, 7, 0));
		us = 0;
		for (int i < 20) { let t0 = Internal.GetTickCountMicro(); Cmd4(0x24000000 | (W * 4) << 12 | (H * 4), 0, 0, (1 << 10) << 16 | (1 << 10)); us += Internal.GetTickCountMicro() - t0; }
		Console.WriteLine($"  2-cycle texrect, bilinear, blend:  {us * 1000 / (20 * Pixels)} ns/pixel");
	}

	public static int Run()
	{
		sR = new RdpRenderer();
		sRam = new uint32[RamSize / 4]*;
		sHidden = new uint8[RamSize / 2]*;
		defer { delete sR; delete sRam; delete sHidden; }
		Clear();
		sPass = 0;
		sFail = 0;
		TestLuts();
		TestFill();
		TestShadedTriangle();
		TestDepth();
		TestDitherAndBlend();
		TestTexturedTriangle();
		TestTexture();
		TestCopyAndTlut();
		TestTwoCycle();
		TestTextureFormats();
		TestFastVsReference();
		Console.WriteLine($"RDP tests: {sPass} passed, {sFail} failed");
		{
			String env = scope .();
			if (Environment.GetEnvironmentVariable("N64_RDP_BENCH", env) case .Ok)
			{
				Console.WriteLine("RDP micro benchmarks:");
				sR.MicroBench();
				Console.WriteLine("RDP throughput (optimized path):");
				Clear();
				Bench();
				Console.WriteLine("RDP throughput (reference path):");
				RdpRenderer.sReference = true;
				Clear();
				Bench();
				RdpRenderer.sReference = false;
			}
		}
		return sFail == 0 ? 0 : 1;
	}
}
