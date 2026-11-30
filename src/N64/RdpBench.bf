// Micro benchmarks of renderer internals (N64_RDP_TEST=1 N64_RDP_BENCH=2): used to find per-pixel hot spots.
using System;

namespace BeefEmu.N64;

extension RdpRenderer
{
	public void MicroBench()
	{
		const int32 N = 5000000;
		mFbFmt = RdpC.Fb5551;
		mFbWidth = 64;
		mFbAddr = 0x100000;
		mDepthAddr = 0x120000;
		UpdateFbIndices();
		mFbAlias = false;
		for (int i < 1024) mTmemWords[i] = (uint32)(i * 0x9e3779b1U);
		int64 sink = 0;

		var t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { LoadVramColor(0x80000U + (uint32)(i & 4095)); sink += mPix.cur.x; }
		Console.WriteLine($"  LoadVramColor (5551):      {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { LoadVramDepth(0x90000U + (uint32)(i & 4095)); sink += mPix.curDepth; }
		Console.WriteLine($"  LoadVramDepth:             {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		mPix.colorDirty = true;
		mPix.cur = .(0xf8, 0x40, 0x10, 0xe0);
		for (int32 i < N) { StoreVramColor(0x80000U + (uint32)(i & 4095)); }
		Console.WriteLine($"  StoreVramColor (5551):     {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { sink += Vram16(0x80000U + (uint32)(i & 4095)); }
		Console.WriteLine($"  Vram16:                    {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		RdpSpan span = default;
		for (int k < 4) { span.xleft[k] = 10; span.xright[k] = 1000; }
		for (int32 i < N) { sink += ComputeCoverage(&span, 50 + (i & 7)); }
		Console.WriteLine($"  ComputeCoverage:           {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		RdpTile tile = default;
		tile.fmt = 0; tile.size = 2; tile.stride = 16; tile.maskS = 3; tile.maskT = 3; tile.flags = 0;
		int32[4] factors = default;
		for (int32 i < N) { let t = SampleTexture(ref tile, (i & 255) << 5, (i >> 4 & 63) << 5, false, false, false, false, false, true, &factors[0], .()); sink += t.x; }
		Console.WriteLine($"  SampleTexture (point):     {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { let t = TexelRgba16(ref tile, i & 7, (i >> 3) & 7); sink += t.x; }
		Console.WriteLine($"  TexelRgba16:               {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { sink += CombinerEquation(i & 255, 0x20, 0x40, i & 15); }
		Console.WriteLine($"  CombinerEquation:          {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { int32 a, b; bool ov = false; PerspectiveDivide((int32)i & 0xfff, 5, 0x4000 + ((int32)i & 0xff), ref ov, out a, out b); sink += a; }
		Console.WriteLine($"  PerspectiveDivide:         {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		t0 = Internal.GetTickCountMicro();
		for (int32 i < N) { RdpIv4 c; InterpolateRgba(&span.rgba[0], &span.rgba[0], &span.rgba[0], i & 3, 0xff, out c); sink += c.x; }
		Console.WriteLine($"  InterpolateRgba:           {(Internal.GetTickCountMicro() - t0) * 1000 / N} ns");

		Console.WriteLine($"  (sink {sink})");
	}
}
