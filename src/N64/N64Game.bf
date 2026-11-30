using System;
using System.IO;
using System.Collections;

namespace BeefEmu.N64;

// The currently loaded N64 game (IGame for the window frontend).
class N64Game : IGame
{
	public N64System mSys;
	public String mRomPath = new .() ~ delete _;
	uint32* mBlank;

	public this()
	{
		mBlank = (uint32*)Internal.StdMalloc(Vi.Width * Vi.MaxHeight * 4);
		for (int i < Vi.Width * Vi.MaxHeight) mBlank[i] = 0xff000000;
	}

	public ~this()
	{
		Close();
		Internal.StdFree(mBlank);
	}

	public StringView Name => "Nintendo 64";
	public StringView RomPath => mRomPath;
	public bool Loaded => mSys != null;
	// with the GPU renderer's internal upscaling the picture is F times larger in both directions (Vi.mOutScale, decided at every Refresh)
	public int32 Width => mSys != null ? 640 * mSys.mVi.mOutScale : 640;
	public int32 Height => mSys != null ? mSys.mVi.mHeight * mSys.mVi.mOutScale : 480;
	public int32 DefaultScale => 1;
	public int32 AudioChannels => 2;
	public int32 AudioRate => 44100;
	public double FrameMs => (mSys != null && mSys.IsPal) ? 1000.0 / 50.0 : 1000.0 / 59.94;
	public uint32* Pixels => mSys != null ? (mSys.mVi.mOutScale > 1 ? mSys.mVi.mHiPixels : mSys.mVi.mPixels) : mBlank;

	public bool Accepts(StringView path)
	{
		return path.EndsWith(".z64", .OrdinalIgnoreCase) || path.EndsWith(".n64", .OrdinalIgnoreCase) || path.EndsWith(".v64", .OrdinalIgnoreCase);
	}

	public void Close()
	{
		if (mSys == null) return;
		mSys.mCart.SaveFiles();
		delete mSys;
		mSys = null;
	}

	public bool Load(StringView path, String error)
	{
		var rom = scope List<uint8>();
		if (File.ReadAll(path, rom) case .Err)
		{
			error.AppendF("cannot read {}", path);
			return false;
		}

		let sys = new N64System();
		if (!sys.LoadRom(Span<uint8>(rom.Ptr, rom.Count), error))
		{
			delete sys;
			return false;
		}
		sys.mCart.LoadSaves(path);
		sys.Power();

		Close(); // releases the previous game first
		mSys = sys;
		mRomPath.Set(path);
		return true;
	}

	public void Reset() { if (mSys != null) mSys.Power(); }
	public void ToggleGpu() { if (mSys != null) mSys.mRdp.ToggleGpu(); }
	// F7: GPU renderer internal resolution 1x -> 2x -> 4x; returns the new factor, 0 when the GPU renderer is not running
	public int32 CycleUpscale() => mSys != null ? mSys.mRdp.CycleUpscale() : 0;
	public void RendererLabel(String label) { if (mSys != null) mSys.mRdp.mRenderer.GpuLabel(label); }
	public void SetPad(PadState p)
	{
		if (mSys == null) return;
		var n = ref mSys.mPad1.mPad;
		// arrow keys are the analog stick, T/F/G/H the digital pad, I/J/K/L the C buttons
		n.up = p.dUp;
		n.down = p.dDown;
		n.left = p.dLeft;
		n.right = p.dRight;
		n.cUp = p.cUp;
		n.cDown = p.cDown;
		n.cLeft = p.cLeft;
		n.cRight = p.cRight;
		int32 sx = (p.right ? 1 : 0) - (p.left ? 1 : 0);
		int32 sy = (p.down ? 1 : 0) - (p.up ? 1 : 0);
		// digital keys push each axis to full deflection, as ares does for a keyboard
		int32 mag = p.slow ? 35 : 85; // hold Left Shift for fine movement
		n.x = (int8)(sx * mag);
		n.y = (int8)(sy * mag);
		n.a = p.a;
		n.b = p.b;
		n.l = p.l;
		n.r = p.r;
		n.start = p.start;
		n.z = p.select;
	}

	public void RunFrame()
	{
		mSys.RunFrame();
		mSys.mRdp.GpuMaintain();
	}

	public int32 DrainAudio(float* buffer, int32 capacity) => mSys != null ? mSys.mAi.Drain(buffer, capacity) : 0;
}
