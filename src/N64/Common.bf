// Copyright (c) 2004-2025 ares team, Near et al.
// Licensed under the ISC license; see ../../LICENSE-ares.txt.
// Shared definitions for the N64 port (ares/n64/n64.hpp, memory/bus.hpp). See N64_PORT.md for the split of work.
namespace BeefEmu.N64;

// ares: enum : u32 { Byte = 1, Half = 2, Word = 4, Dual = 8, DCache = 16, ICache = 32 }
static class Sz
{
	public const int Byte = 1;
	public const int Half = 2;
	public const int Word = 4;
	public const int Dual = 8;
	public const int DCache = 16; // burst size selectors for ReadBurst/WriteBurst
	public const int ICache = 32;
}

// ares: enum class RBusDevice (devices that can request RI to access RDRAM)
enum RBusDevice
{
	UNKNOWN,
	VR4300_ICACHE,
	VR4300_DCACHE,
	VR4300_UNCACHED,
	SP_DMA,
	PI_DMA,
	SI_DMA,
	VI_DMA,
	AI_DMA,
	DP_DMA,
	DP_DRAW,
	ARES_DEBUGGER
}

// ares: Queue event ids (cpu.synchronize dispatches them)
static class QueueEvent
{
	public const uint32 PI_DMA_Read = 0;
	public const uint32 PI_DMA_Write = 1;
	public const uint32 PI_BUS_Write = 2;
	public const uint32 SI_DMA_Read = 3;
	public const uint32 SI_DMA_Write = 4;
	public const uint32 SI_BUS_Write = 5;
	public const uint32 RTC_Tick = 6;
	public const uint32 EEPROM_Write = 7;
	public const uint32 Flash_Complete = 8;
}

// What the CPU needs from the rest of the machine (the "bus" and the other RCP components).
// Implemented by N64System (RCP side). `thread` is the CPU's Thread, used for synchronization.
interface IBus
{
	uint64 Read(int size, uint32 address, RBusDevice device);
	void Write(int size, uint32 address, uint64 data, RBusDevice device);
	/// kind is Sz.DCache (4 words) or Sz.ICache (8 words); returns false if the address is not burstable (CPU gets frozen)
	bool ReadBurst(int kind, uint32 address, uint32* data);
	bool WriteBurst(int kind, uint32 address, uint32* data);
	/// Called from Cpu.Synchronize(): `clocks` CPU clocks (ares Thread::clock units) elapsed since the last call.
	/// Implementation subtracts them from the other threads' clocks, runs vi/ai/rsp/rdp/pif Main() and steps the event queue.
	void OnSynchronize(int64 clocks);
	/// True once the VI finished a frame (ares: vi.refreshed); Cpu.Main() loops until it is set, then clears it.
	bool FrameRefreshed { get; set; }
}

// What the RCP side needs from the CPU. Implemented by Cpu.
interface ICpu
{
	void SetInterruptPending(int bit, bool value);   // ares CPU::setInterruptPending (Interrupt::RCP = 2, Timer = 7 ...)
	void SetSysadFrozen(bool frozen);                // scc.sysadFrozen
	void SetNmiPending(bool pending);                // scc.nmiPending
	void Step(uint32 clocks);                        // Thread::step (CPU clock units, i.e. half-cycles)
	int64 Clock { get; }                             // Thread::clock
	uint64 Pc { get; }
	void ForceSynchronize();
}
