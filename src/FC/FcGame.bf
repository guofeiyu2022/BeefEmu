using System;
using System.IO;
using System.Collections;

namespace BeefEmu.FC;

// The currently loaded Famicom game: owns the Famicom and flushes battery RAM when it is replaced or closed.
class FcGame : IGame
{
	public Famicom mSys;
	public String mRomPath = new .() ~ delete _;
	public bool mForcePal;
	public bool mSaveEnabled = true;
	String mSavePath = new .() ~ delete _;

	public ~this() { Close(); }

	public StringView Name => "Famicom";
	public StringView RomPath => mRomPath;
	public bool Loaded => mSys != null;
	public int32 Width => 256;
	public int32 Height => 240;
	public int32 DefaultScale => 3;
	public int32 AudioChannels => 1;
	public int32 AudioRate => (int32)Apu.kOutRate;
	public double FrameMs => (mSys != null && mSys.IsPal) ? 1000.0 / 50.0070 : 1000.0 / 60.0988;
	public uint32* Pixels => &mSys.mPpu.mFrame[0];

	public bool Accepts(StringView path) => path.EndsWith(".nes", .OrdinalIgnoreCase);

	public void Close()
	{
		if (mSys == null) return;
		if (mSaveEnabled) mSys.mCart.SaveRam(mSavePath);
		delete mSys;
		mSys = null;
	}

	public bool Load(StringView path, String error)
	{
		var file = scope List<uint8>();
		if (File.ReadAll(path, file) case .Err)
		{
			error.AppendF("cannot read {}", path);
			return false;
		}

		Region region;
		Board board = Board.CreateFromInes(file, error, out region);
		if (board == null) return false;
		if (mForcePal) region = .PAL;

		Close(); // saves the previous game first
		mSys = new Famicom(region);
		mSys.InsertCartridge(board);
		mSys.Power(false);

		mRomPath.Set(path);
		mSavePath.Clear();
		Path.ChangeExtension(path, ".sav", mSavePath);
		if (mSaveEnabled) board.LoadSave(mSavePath);
		return true;
	}

	public void Reset() { if (mSys != null) mSys.Power(true); }
	public void SetPad(PadState k)
	{
		let pad = mSys.mPad1;
		pad.mUp = k.up;
		pad.mDown = k.down;
		pad.mLeft = k.left;
		pad.mRight = k.right;
		pad.mB = k.b;
		pad.mA = k.a;
		pad.mSelect = k.select;
		pad.mStart = k.start;
	}

	public void RunFrame() { mSys.RunFrame(); }

	public int32 DrainAudio(float* buffer, int32 capacity)
	{
		let samples = mSys.mApu.mSamples;
		int32 n = Math.Min((int32)samples.Count, capacity);
		for (int32 i < n) buffer[i] = samples[i];
		samples.RemoveRange(0, n);
		return n;
	}
}
