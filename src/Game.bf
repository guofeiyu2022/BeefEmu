using System;

namespace BeefEmu;

// Pressed buttons, filled by the window frontend each frame. Cores ignore buttons they do not have.
struct PadState
{
	public bool up, down, left, right, a, b, l, r, start, select;
	// SNES: X and Y buttons
	public bool x, y;
	// PS1: L2 and R2
	public bool l2, r2;
	// extra N64 inputs: C buttons and a separate digital pad (up/down/left/right drive the analog stick there)
	public bool cUp, cDown, cLeft, cRight, dUp, dDown, dLeft, dRight;
	/// N64: held to push the analog stick only part of the way (fine cursor movement)
	public bool slow;
}

// What the window frontend needs from an emulated system.
interface IGame
{
	StringView Name { get; }
	StringView RomPath { get; }
	bool Loaded { get; }
	int32 Width { get; }
	int32 Height { get; }
	int32 DefaultScale { get; }
	int32 AudioChannels { get; }
	int32 AudioRate { get; }
	double FrameMs { get; }
	/// ARGB8888 picture, Width * Height pixels
	uint32* Pixels { get; }
	/// ROM file extensions this core accepts, e.g. ".nes"
	bool Accepts(StringView path);
	/// Loads a ROM (saving the previous game first). Returns false and fills `error` on failure.
	bool Load(StringView path, String error);
	void Close();
	void Reset();	void SetPad(PadState pad);
	void RunFrame();
	/// Moves pending audio (interleaved, AudioChannels per frame) into `buffer`; returns the number of floats.
	int32 DrainAudio(float* buffer, int32 capacity);
}
