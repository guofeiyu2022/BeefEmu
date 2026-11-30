using System;

namespace BeefEmu.Vk;

// Structural sanity check of a SPIR-V module before it is handed to the driver (a malformed module can crash some drivers).
// Not a validator: it checks the header, that instruction word counts walk exactly to the end of the module, that the
// module has the mandatory instructions, and that result ids of the common result-producing opcodes are below the bound.
static class SpirvCheck
{
	public const uint32 Magic = 0x0723'0203;

	// Where the result id sits in the instruction (operand index counted from the word after the opcode word); -1 = no result id.
	static int ResultIndex(uint32 op)
	{
		if (op == 11) return 0;                         // OpExtInstImport
		if (op >= 19 && op <= 38) return 0;             // OpType* (OpTypeForwardPointer 39 has no result id)
		if (op == 248) return 0;                        // OpLabel
		if (op >= 41 && op <= 52) return 1;             // OpConstant*/OpSpecConstant*
		switch (op)
		{
		case 54, 59, 61, 65, 66, 81, 80, 113, 128, 132, 176, 197: return 1; // OpFunction, OpVariable, OpLoad, OpAccessChain, ...
		default: return -1;
		}
	}

	public static bool Validate(uint32* w, int count, String err)
	{
		if (w == null || count < 5) { err.Set("module too short for a header"); return false; }
		if (w[0] != Magic)
		{
			if (w[0] == 0x0302'2307) err.Set("module is byte-swapped (magic 0x03022307)");
			else err.AppendF("bad magic number 0x{:X8}", w[0]);
			return false;
		}
		let version = w[1];
		if ((version & 0xff0000ff) != 0 || (version >> 16) != 1 || ((version >> 8) & 0xff) > 3)
		{
			err.AppendF("unsupported SPIR-V version word 0x{:X8} (Vulkan 1.1 accepts 1.0 - 1.3)", version);
			return false;
		}
		let bound = w[3];
		if (bound == 0 || bound > 4'194'304) { err.AppendF("implausible id bound {}", bound); return false; }
		if (w[4] != 0) { err.AppendF("reserved schema word is {} (must be 0)", w[4]); return false; }

		int i = 5;
		uint32 lastOp = 0;
		bool hasEntry = false, hasModel = false;
		int insts = 0;
		while (i < count)
		{
			let hdr = w[i];
			let wc = (int)(hdr >> 16);
			let op = hdr & 0xffff;
			if (wc == 0) { err.AppendF("instruction at word {} has word count 0", i); return false; }
			if (i + wc > count) { err.AppendF("instruction at word {} (opcode {}, {} words) runs past the end of the module ({} words)", i, op, wc, count); return false; }
			let ri = ResultIndex(op);
			if (ri >= 0)
			{
				if (ri + 1 >= wc) { err.AppendF("instruction at word {} (opcode {}) is too short for its result id", i, op); return false; }
				let id = w[i + 1 + ri];
				if (id == 0 || id >= bound) { err.AppendF("instruction at word {} (opcode {}) defines id {} outside the bound {}", i, op, id, bound); return false; }
			}
			if (op == 15) hasEntry = true;
			if (op == 14) hasModel = true;
			lastOp = op;
			insts++;
			i += wc;
		}
		if (i != count) { err.AppendF("instruction walk ended at word {}, module has {} words", i, count); return false; }
		if (!hasModel) { err.Set("no OpMemoryModel"); return false; }
		if (!hasEntry) { err.Set("no OpEntryPoint"); return false; }
		if (lastOp != 56) { err.AppendF("last instruction is opcode {}, expected OpFunctionEnd (56)", lastOp); return false; }
		return true;
	}
}
