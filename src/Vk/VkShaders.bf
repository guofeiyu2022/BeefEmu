// Hand-assembled SPIR-V 1.3 compute shaders for the Vulkan smoke test (no compiler was available, so they were assembled by a
// small script and every instruction is annotated). Both use local_size_x as specialization constant 0 (default 64),
// one push constant uint (element count) at offset 0, and storage buffers in descriptor set 0.
//
//   Scale:      GLSL equivalent
//                 layout(local_size_x_id = 0) in;
//                 layout(push_constant) uniform PC { uint count; } pc;
//                 layout(set=0,binding=0) buffer In  { uint data[]; } inb;
//                 layout(set=0,binding=1) buffer Out { uint data[]; } outb;
//                 void main() { uint i = gl_GlobalInvocationID.x; if (i < pc.count) outb.data[i] = inb.data[i] * 3u + 1u; }
//
//   SmallTypes: same skeleton with 16-bit and 8-bit storage buffer members. Only the storage capabilities
//               (StorageBuffer16BitAccess / StorageBuffer8BitAccess) are declared, like the SMALL_TYPES=0 shaders of ParaLLEl-RDP:
//                 binding 0: uint16_t in16[];  binding 1: uint8_t in8[];  binding 2: uint16_t out16[];
//                 binding 3: uint8_t out8[];   binding 4: uint out32[];
//                 a = uint(in16[i]); b = uint(in8[i]);
//                 out32[i] = a * 1000u + b;  out16[i] = uint16_t(a + b);  out8[i] = uint8_t(a ^ b);
namespace BeefEmu.Vk;

static class VkShaders
{
	public const uint32 ScaleBindings = 2;
	public const uint32 SmallTypesBindings = 5;
	public const uint32 DefaultWorkgroup = 64;

	public static uint32[226] ScaleWords = .(
		// Scale: 36 ids, bound 37
		0x0723'0203, 0x0001'0300, 0, 37, 0, // magic, SPIR-V 1.3, generator 0, id bound, schema
		0x00020011, 0x00000001,  // OpCapability Shader
		0x0003000E, 0x00000000, 0x00000001,  // OpMemoryModel Logical GLSL450
		0x0006000F, 0x00000005, 0x00000001, 0x6E69616D, 0x00000000, 0x00000002,  // OpEntryPoint GLCompute %main=1 "main" %gid=2
		0x00060010, 0x00000001, 0x00000011, 0x00000001, 0x00000001, 0x00000001,  // OpExecutionMode %main=1 LocalSize 1 1 1
		0x00040047, 0x00000002, 0x0000000B, 0x0000001C,  // OpDecorate %gid=2 BuiltIn GlobalInvocationId
		0x00040047, 0x00000003, 0x00000001, 0x00000000,  // OpDecorate %wgx=3 SpecId 0
		0x00040047, 0x00000004, 0x0000000B, 0x00000019,  // OpDecorate %wgsize=4 BuiltIn WorkgroupSize
		0x00040047, 0x00000005, 0x00000006, 0x00000004,  // OpDecorate %rarr=5 ArrayStride 4
		0x00030047, 0x00000006, 0x00000002,  // OpDecorate %sbuf=6 Block
		0x00050048, 0x00000006, 0x00000000, 0x00000023, 0x00000000,  // OpMemberDecorate %sbuf=6 0 Offset 0
		0x00030047, 0x00000007, 0x00000002,  // OpDecorate %pcs=7 Block
		0x00050048, 0x00000007, 0x00000000, 0x00000023, 0x00000000,  // OpMemberDecorate %pcs=7 0 Offset 0
		0x00040047, 0x00000008, 0x00000022, 0x00000000,  // OpDecorate %in=8 DescriptorSet 0
		0x00040047, 0x00000008, 0x00000021, 0x00000000,  // OpDecorate %in=8 Binding 0
		0x00040047, 0x00000009, 0x00000022, 0x00000000,  // OpDecorate %out=9 DescriptorSet 0
		0x00040047, 0x00000009, 0x00000021, 0x00000001,  // OpDecorate %out=9 Binding 1
		0x00020013, 0x0000000A,  // OpTypeVoid %void=10
		0x00030021, 0x0000000B, 0x0000000A,  // OpTypeFunction %fn=11 %void=10
		0x00040015, 0x0000000C, 0x00000020, 0x00000000,  // OpTypeInt %u32=12 32 0
		0x00040017, 0x0000000D, 0x0000000C, 0x00000003,  // OpTypeVector %v3u32=13 %u32=12 3
		0x00040020, 0x0000000E, 0x00000001, 0x0000000D,  // OpTypePointer %p_in_v3=14 Input %v3u32=13
		0x0004003B, 0x0000000E, 0x00000002, 0x00000001,  // OpVariable %p_in_v3=14 %gid=2 Input
		0x00040032, 0x0000000C, 0x00000003, 0x00000040,  // OpSpecConstant %u32=12 %wgx=3 64
		0x0004002B, 0x0000000C, 0x0000000F, 0x00000001,  // OpConstant %u32=12 %c1=15 1
		0x00060033, 0x0000000D, 0x00000004, 0x00000003, 0x0000000F, 0x0000000F,  // OpSpecConstantComposite %v3u32=13 %wgsize=4 %wgx=3 %c1=15 %c1=15
		0x0003001D, 0x00000005, 0x0000000C,  // OpTypeRuntimeArray %rarr=5 %u32=12
		0x0003001E, 0x00000006, 0x00000005,  // OpTypeStruct %sbuf=6 %rarr=5
		0x00040020, 0x00000010, 0x0000000C, 0x00000006,  // OpTypePointer %p_sb_sbuf=16 StorageBuffer %sbuf=6
		0x0004003B, 0x00000010, 0x00000008, 0x0000000C,  // OpVariable %p_sb_sbuf=16 %in=8 StorageBuffer
		0x0004003B, 0x00000010, 0x00000009, 0x0000000C,  // OpVariable %p_sb_sbuf=16 %out=9 StorageBuffer
		0x0003001E, 0x00000007, 0x0000000C,  // OpTypeStruct %pcs=7 %u32=12
		0x00040020, 0x00000011, 0x00000009, 0x00000007,  // OpTypePointer %p_pc_pcs=17 PushConstant %pcs=7
		0x0004003B, 0x00000011, 0x00000012, 0x00000009,  // OpVariable %p_pc_pcs=17 %pc=18 PushConstant
		0x00040020, 0x00000013, 0x0000000C, 0x0000000C,  // OpTypePointer %p_sb_u32=19 StorageBuffer %u32=12
		0x00040020, 0x00000014, 0x00000009, 0x0000000C,  // OpTypePointer %p_pc_u32=20 PushConstant %u32=12
		0x0004002B, 0x0000000C, 0x00000015, 0x00000000,  // OpConstant %u32=12 %c0=21 0
		0x0004002B, 0x0000000C, 0x00000016, 0x00000003,  // OpConstant %u32=12 %c3=22 3
		0x00020014, 0x00000017,  // OpTypeBool %bool=23
		0x00050036, 0x0000000A, 0x00000001, 0x00000000, 0x0000000B,  // OpFunction %void=10 %main=1 0 %fn=11
		0x000200F8, 0x00000018,  // OpLabel %entry=24
		0x0004003D, 0x0000000D, 0x00000019, 0x00000002,  // OpLoad %v3u32=13 %gidv=25 %gid=2
		0x00050051, 0x0000000C, 0x0000001A, 0x00000019, 0x00000000,  // OpCompositeExtract %u32=12 %i=26 %gidv=25 0
		0x00050041, 0x00000014, 0x0000001B, 0x00000012, 0x00000015,  // OpAccessChain %p_pc_u32=20 %pcp=27 %pc=18 %c0=21
		0x0004003D, 0x0000000C, 0x0000001C, 0x0000001B,  // OpLoad %u32=12 %count=28 %pcp=27
		0x000500B0, 0x00000017, 0x0000001D, 0x0000001A, 0x0000001C,  // OpULessThan %bool=23 %cond=29 %i=26 %count=28
		0x000300F7, 0x0000001E, 0x00000000,  // OpSelectionMerge %merge=30 None
		0x000400FA, 0x0000001D, 0x0000001F, 0x0000001E,  // OpBranchConditional %cond=29 %then=31 %merge=30
		0x000200F8, 0x0000001F,  // OpLabel %then=31
		0x00060041, 0x00000013, 0x00000020, 0x00000008, 0x00000015, 0x0000001A,  // OpAccessChain %p_sb_u32=19 %pin=32 %in=8 %c0=21 %i=26
		0x0004003D, 0x0000000C, 0x00000021, 0x00000020,  // OpLoad %u32=12 %x=33 %pin=32
		0x00050084, 0x0000000C, 0x00000022, 0x00000021, 0x00000016,  // OpIMul %u32=12 %x3=34 %x=33 %c3=22
		0x00050080, 0x0000000C, 0x00000023, 0x00000022, 0x0000000F,  // OpIAdd %u32=12 %x31=35 %x3=34 %c1=15
		0x00060041, 0x00000013, 0x00000024, 0x00000009, 0x00000015, 0x0000001A,  // OpAccessChain %p_sb_u32=19 %pout=36 %out=9 %c0=21 %i=26
		0x0003003E, 0x00000024, 0x00000023,  // OpStore %pout=36 %x31=35
		0x000200F9, 0x0000001E,  // OpBranch %merge=30
		0x000200F8, 0x0000001E,  // OpLabel %merge=30
		0x000100FD,  // OpReturn 
		0x00010038,  // OpFunctionEnd 
	);

	public static uint32[387] SmallTypesWords = .(
		// SmallTypes: 59 ids, bound 60
		0x0723'0203, 0x0001'0300, 0, 60, 0, // magic, SPIR-V 1.3, generator 0, id bound, schema
		0x00020011, 0x00000001,  // OpCapability Shader
		0x00020011, 0x00001151,  // OpCapability StorageBuffer16BitAccess
		0x00020011, 0x00001160,  // OpCapability StorageBuffer8BitAccess
		0x0007000A, 0x5F565053, 0x5F52484B, 0x74696238, 0x6F74735F, 0x65676172, 0x00000000,  // OpExtension "SPV_KHR_8bit_storage"
		0x0003000E, 0x00000000, 0x00000001,  // OpMemoryModel Logical GLSL450
		0x0006000F, 0x00000005, 0x00000001, 0x6E69616D, 0x00000000, 0x00000002,  // OpEntryPoint GLCompute %main=1 "main" %gid=2
		0x00060010, 0x00000001, 0x00000011, 0x00000001, 0x00000001, 0x00000001,  // OpExecutionMode %main=1 LocalSize 1 1 1
		0x00040047, 0x00000002, 0x0000000B, 0x0000001C,  // OpDecorate %gid=2 BuiltIn GlobalInvocationId
		0x00040047, 0x00000003, 0x00000001, 0x00000000,  // OpDecorate %wgx=3 SpecId 0
		0x00040047, 0x00000004, 0x0000000B, 0x00000019,  // OpDecorate %wgsize=4 BuiltIn WorkgroupSize
		0x00040047, 0x00000005, 0x00000006, 0x00000002,  // OpDecorate %rarr16=5 ArrayStride 2
		0x00040047, 0x00000006, 0x00000006, 0x00000001,  // OpDecorate %rarr8=6 ArrayStride 1
		0x00040047, 0x00000007, 0x00000006, 0x00000004,  // OpDecorate %rarr32=7 ArrayStride 4
		0x00030047, 0x00000008, 0x00000002,  // OpDecorate %s16=8 Block
		0x00050048, 0x00000008, 0x00000000, 0x00000023, 0x00000000,  // OpMemberDecorate %s16=8 0 Offset 0
		0x00030047, 0x00000009, 0x00000002,  // OpDecorate %s8=9 Block
		0x00050048, 0x00000009, 0x00000000, 0x00000023, 0x00000000,  // OpMemberDecorate %s8=9 0 Offset 0
		0x00030047, 0x0000000A, 0x00000002,  // OpDecorate %s32=10 Block
		0x00050048, 0x0000000A, 0x00000000, 0x00000023, 0x00000000,  // OpMemberDecorate %s32=10 0 Offset 0
		0x00030047, 0x0000000B, 0x00000002,  // OpDecorate %pcs=11 Block
		0x00050048, 0x0000000B, 0x00000000, 0x00000023, 0x00000000,  // OpMemberDecorate %pcs=11 0 Offset 0
		0x00040047, 0x0000000C, 0x00000022, 0x00000000,  // OpDecorate %in16=12 DescriptorSet 0
		0x00040047, 0x0000000C, 0x00000021, 0x00000000,  // OpDecorate %in16=12 Binding 0
		0x00040047, 0x0000000D, 0x00000022, 0x00000000,  // OpDecorate %in8=13 DescriptorSet 0
		0x00040047, 0x0000000D, 0x00000021, 0x00000001,  // OpDecorate %in8=13 Binding 1
		0x00040047, 0x0000000E, 0x00000022, 0x00000000,  // OpDecorate %out16=14 DescriptorSet 0
		0x00040047, 0x0000000E, 0x00000021, 0x00000002,  // OpDecorate %out16=14 Binding 2
		0x00040047, 0x0000000F, 0x00000022, 0x00000000,  // OpDecorate %out8=15 DescriptorSet 0
		0x00040047, 0x0000000F, 0x00000021, 0x00000003,  // OpDecorate %out8=15 Binding 3
		0x00040047, 0x00000010, 0x00000022, 0x00000000,  // OpDecorate %out32=16 DescriptorSet 0
		0x00040047, 0x00000010, 0x00000021, 0x00000004,  // OpDecorate %out32=16 Binding 4
		0x00020013, 0x00000011,  // OpTypeVoid %void=17
		0x00030021, 0x00000012, 0x00000011,  // OpTypeFunction %fn=18 %void=17
		0x00040015, 0x00000013, 0x00000020, 0x00000000,  // OpTypeInt %u32=19 32 0
		0x00040015, 0x00000014, 0x00000010, 0x00000000,  // OpTypeInt %u16=20 16 0
		0x00040015, 0x00000015, 0x00000008, 0x00000000,  // OpTypeInt %u8=21 8 0
		0x00040017, 0x00000016, 0x00000013, 0x00000003,  // OpTypeVector %v3u32=22 %u32=19 3
		0x00040020, 0x00000017, 0x00000001, 0x00000016,  // OpTypePointer %p_in_v3=23 Input %v3u32=22
		0x0004003B, 0x00000017, 0x00000002, 0x00000001,  // OpVariable %p_in_v3=23 %gid=2 Input
		0x00040032, 0x00000013, 0x00000003, 0x00000040,  // OpSpecConstant %u32=19 %wgx=3 64
		0x0004002B, 0x00000013, 0x00000018, 0x00000001,  // OpConstant %u32=19 %c1=24 1
		0x00060033, 0x00000016, 0x00000004, 0x00000003, 0x00000018, 0x00000018,  // OpSpecConstantComposite %v3u32=22 %wgsize=4 %wgx=3 %c1=24 %c1=24
		0x0003001D, 0x00000005, 0x00000014,  // OpTypeRuntimeArray %rarr16=5 %u16=20
		0x0003001D, 0x00000006, 0x00000015,  // OpTypeRuntimeArray %rarr8=6 %u8=21
		0x0003001D, 0x00000007, 0x00000013,  // OpTypeRuntimeArray %rarr32=7 %u32=19
		0x0003001E, 0x00000008, 0x00000005,  // OpTypeStruct %s16=8 %rarr16=5
		0x0003001E, 0x00000009, 0x00000006,  // OpTypeStruct %s8=9 %rarr8=6
		0x0003001E, 0x0000000A, 0x00000007,  // OpTypeStruct %s32=10 %rarr32=7
		0x00040020, 0x00000019, 0x0000000C, 0x00000008,  // OpTypePointer %p_sb_s16=25 StorageBuffer %s16=8
		0x00040020, 0x0000001A, 0x0000000C, 0x00000009,  // OpTypePointer %p_sb_s8=26 StorageBuffer %s8=9
		0x00040020, 0x0000001B, 0x0000000C, 0x0000000A,  // OpTypePointer %p_sb_s32=27 StorageBuffer %s32=10
		0x0004003B, 0x00000019, 0x0000000C, 0x0000000C,  // OpVariable %p_sb_s16=25 %in16=12 StorageBuffer
		0x0004003B, 0x0000001A, 0x0000000D, 0x0000000C,  // OpVariable %p_sb_s8=26 %in8=13 StorageBuffer
		0x0004003B, 0x00000019, 0x0000000E, 0x0000000C,  // OpVariable %p_sb_s16=25 %out16=14 StorageBuffer
		0x0004003B, 0x0000001A, 0x0000000F, 0x0000000C,  // OpVariable %p_sb_s8=26 %out8=15 StorageBuffer
		0x0004003B, 0x0000001B, 0x00000010, 0x0000000C,  // OpVariable %p_sb_s32=27 %out32=16 StorageBuffer
		0x0003001E, 0x0000000B, 0x00000013,  // OpTypeStruct %pcs=11 %u32=19
		0x00040020, 0x0000001C, 0x00000009, 0x0000000B,  // OpTypePointer %p_pc_pcs=28 PushConstant %pcs=11
		0x0004003B, 0x0000001C, 0x0000001D, 0x00000009,  // OpVariable %p_pc_pcs=28 %pc=29 PushConstant
		0x00040020, 0x0000001E, 0x0000000C, 0x00000013,  // OpTypePointer %p_sb_u32=30 StorageBuffer %u32=19
		0x00040020, 0x0000001F, 0x0000000C, 0x00000014,  // OpTypePointer %p_sb_u16=31 StorageBuffer %u16=20
		0x00040020, 0x00000020, 0x0000000C, 0x00000015,  // OpTypePointer %p_sb_u8=32 StorageBuffer %u8=21
		0x00040020, 0x00000021, 0x00000009, 0x00000013,  // OpTypePointer %p_pc_u32=33 PushConstant %u32=19
		0x0004002B, 0x00000013, 0x00000022, 0x00000000,  // OpConstant %u32=19 %c0=34 0
		0x0004002B, 0x00000013, 0x00000023, 0x000003E8,  // OpConstant %u32=19 %c1000=35 1000
		0x00020014, 0x00000024,  // OpTypeBool %bool=36
		0x00050036, 0x00000011, 0x00000001, 0x00000000, 0x00000012,  // OpFunction %void=17 %main=1 0 %fn=18
		0x000200F8, 0x00000025,  // OpLabel %entry=37
		0x0004003D, 0x00000016, 0x00000026, 0x00000002,  // OpLoad %v3u32=22 %gidv=38 %gid=2
		0x00050051, 0x00000013, 0x00000027, 0x00000026, 0x00000000,  // OpCompositeExtract %u32=19 %i=39 %gidv=38 0
		0x00050041, 0x00000021, 0x00000028, 0x0000001D, 0x00000022,  // OpAccessChain %p_pc_u32=33 %pcp=40 %pc=29 %c0=34
		0x0004003D, 0x00000013, 0x00000029, 0x00000028,  // OpLoad %u32=19 %count=41 %pcp=40
		0x000500B0, 0x00000024, 0x0000002A, 0x00000027, 0x00000029,  // OpULessThan %bool=36 %cond=42 %i=39 %count=41
		0x000300F7, 0x0000002B, 0x00000000,  // OpSelectionMerge %merge=43 None
		0x000400FA, 0x0000002A, 0x0000002C, 0x0000002B,  // OpBranchConditional %cond=42 %then=44 %merge=43
		0x000200F8, 0x0000002C,  // OpLabel %then=44
		0x00060041, 0x0000001F, 0x0000002D, 0x0000000C, 0x00000022, 0x00000027,  // OpAccessChain %p_sb_u16=31 %pa=45 %in16=12 %c0=34 %i=39
		0x0004003D, 0x00000014, 0x0000002E, 0x0000002D,  // OpLoad %u16=20 %a16=46 %pa=45
		0x00040071, 0x00000013, 0x0000002F, 0x0000002E,  // OpUConvert %u32=19 %a=47 %a16=46
		0x00060041, 0x00000020, 0x00000030, 0x0000000D, 0x00000022, 0x00000027,  // OpAccessChain %p_sb_u8=32 %pb=48 %in8=13 %c0=34 %i=39
		0x0004003D, 0x00000015, 0x00000031, 0x00000030,  // OpLoad %u8=21 %b8=49 %pb=48
		0x00040071, 0x00000013, 0x00000032, 0x00000031,  // OpUConvert %u32=19 %b=50 %b8=49
		0x00050084, 0x00000013, 0x00000033, 0x0000002F, 0x00000023,  // OpIMul %u32=19 %a1000=51 %a=47 %c1000=35
		0x00050080, 0x00000013, 0x00000034, 0x00000033, 0x00000032,  // OpIAdd %u32=19 %r32=52 %a1000=51 %b=50
		0x00060041, 0x0000001E, 0x00000035, 0x00000010, 0x00000022, 0x00000027,  // OpAccessChain %p_sb_u32=30 %po32=53 %out32=16 %c0=34 %i=39
		0x0003003E, 0x00000035, 0x00000034,  // OpStore %po32=53 %r32=52
		0x00050080, 0x00000013, 0x00000036, 0x0000002F, 0x00000032,  // OpIAdd %u32=19 %sum=54 %a=47 %b=50
		0x00040071, 0x00000014, 0x00000037, 0x00000036,  // OpUConvert %u16=20 %sum16=55 %sum=54
		0x00060041, 0x0000001F, 0x00000038, 0x0000000E, 0x00000022, 0x00000027,  // OpAccessChain %p_sb_u16=31 %po16=56 %out16=14 %c0=34 %i=39
		0x0003003E, 0x00000038, 0x00000037,  // OpStore %po16=56 %sum16=55
		0x000500C5, 0x00000013, 0x00000039, 0x0000002F, 0x00000032,  // OpBitwiseXor %u32=19 %xr=57 %a=47 %b=50
		0x00040071, 0x00000015, 0x0000003A, 0x00000039,  // OpUConvert %u8=21 %xr8=58 %xr=57
		0x00060041, 0x00000020, 0x0000003B, 0x0000000F, 0x00000022, 0x00000027,  // OpAccessChain %p_sb_u8=32 %po8=59 %out8=15 %c0=34 %i=39
		0x0003003E, 0x0000003B, 0x0000003A,  // OpStore %po8=59 %xr8=58
		0x000200F9, 0x0000002B,  // OpBranch %merge=43
		0x000200F8, 0x0000002B,  // OpLabel %merge=43
		0x000100FD,  // OpReturn 
		0x00010038,  // OpFunctionEnd 
	);

}
