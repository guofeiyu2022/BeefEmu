// Hand-declared subset of vulkan_core.h (Vulkan 1.1 + a few extension structs), enough for compute work.
// Every struct is [CRepr] and written in exactly the field order of the C header. Dispatchable handles are void*,
// non-dispatchable handles are uint64 (the 64-bit ABI). VkBool32 is uint32, VkFlags is uint32, VkDeviceSize is uint64.
// VkTest checks sizeof() of the larger structs against the values published by the Vulkan spec / headers.
using System;

namespace BeefEmu.Vk;

static class VkConst
{
	// VkResult
	public const int32 SUCCESS = 0, NOT_READY = 1, TIMEOUT = 2, EVENT_SET = 3, EVENT_RESET = 4, INCOMPLETE = 5;
	public const int32 ERROR_OUT_OF_HOST_MEMORY = -1, ERROR_OUT_OF_DEVICE_MEMORY = -2, ERROR_INITIALIZATION_FAILED = -3,
		ERROR_DEVICE_LOST = -4, ERROR_MEMORY_MAP_FAILED = -5, ERROR_LAYER_NOT_PRESENT = -6, ERROR_EXTENSION_NOT_PRESENT = -7,
		ERROR_FEATURE_NOT_PRESENT = -8, ERROR_INCOMPATIBLE_DRIVER = -9, ERROR_TOO_MANY_OBJECTS = -10,
		ERROR_FORMAT_NOT_SUPPORTED = -11, ERROR_FRAGMENTED_POOL = -12, ERROR_UNKNOWN = -13;

	// VkStructureType
	public const int32 ST_APPLICATION_INFO = 0, ST_INSTANCE_CREATE_INFO = 1, ST_DEVICE_QUEUE_CREATE_INFO = 2, ST_DEVICE_CREATE_INFO = 3,
		ST_SUBMIT_INFO = 4, ST_MEMORY_ALLOCATE_INFO = 5, ST_MAPPED_MEMORY_RANGE = 6, ST_FENCE_CREATE_INFO = 8,
		ST_QUERY_POOL_CREATE_INFO = 11, ST_BUFFER_CREATE_INFO = 12, ST_BUFFER_VIEW_CREATE_INFO = 13, ST_SHADER_MODULE_CREATE_INFO = 16,
		ST_PIPELINE_SHADER_STAGE_CREATE_INFO = 18, ST_COMPUTE_PIPELINE_CREATE_INFO = 29, ST_PIPELINE_LAYOUT_CREATE_INFO = 30,
		ST_DESCRIPTOR_SET_LAYOUT_CREATE_INFO = 32, ST_DESCRIPTOR_POOL_CREATE_INFO = 33, ST_DESCRIPTOR_SET_ALLOCATE_INFO = 34,
		ST_WRITE_DESCRIPTOR_SET = 35, ST_COMMAND_POOL_CREATE_INFO = 39, ST_COMMAND_BUFFER_ALLOCATE_INFO = 40,
		ST_COMMAND_BUFFER_BEGIN_INFO = 42, ST_MEMORY_BARRIER = 46;
	public const int32 ST_PHYSICAL_DEVICE_FEATURES_2 = 1000059000, ST_PHYSICAL_DEVICE_PROPERTIES_2 = 1000059001,
		ST_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES = 1000094000, ST_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES = 1000083000,
		ST_PHYSICAL_DEVICE_8BIT_STORAGE_FEATURES = 1000177000, ST_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES = 1000082000,
		ST_PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES = 1000207000, ST_PHYSICAL_DEVICE_DRIVER_PROPERTIES = 1000196000,
		ST_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_PROPERTIES = 1000225000, ST_PHYSICAL_DEVICE_SUBGROUP_SIZE_CONTROL_FEATURES = 1000225002,
		ST_PHYSICAL_DEVICE_EXTERNAL_MEMORY_HOST_PROPERTIES = 1000178002,
		ST_IMPORT_MEMORY_HOST_POINTER_INFO = 1000178000, ST_MEMORY_HOST_POINTER_PROPERTIES = 1000178001,
		ST_EXTERNAL_MEMORY_BUFFER_CREATE_INFO = 1000072000;
	public const uint32 HANDLE_TYPE_HOST_ALLOCATION = 0x80;
	public const int32 ST_DEBUG_UTILS_MESSENGER_CREATE_INFO = 1000128004, ST_DEBUG_UTILS_MESSENGER_CALLBACK_DATA = 1000128003;
	public const uint32 DEBUG_SEVERITY_VERBOSE = 1, DEBUG_SEVERITY_INFO = 0x10, DEBUG_SEVERITY_WARNING = 0x100, DEBUG_SEVERITY_ERROR = 0x1000;
	public const uint32 DEBUG_TYPE_GENERAL = 1, DEBUG_TYPE_VALIDATION = 2, DEBUG_TYPE_PERFORMANCE = 4;

	public static uint32 MakeVersion(uint32 major, uint32 minor, uint32 patch) => (major << 22) | (minor << 12) | patch;
	public const uint32 API_VERSION_1_0 = 1 << 22;
	public const uint32 API_VERSION_1_1 = (1 << 22) | (1 << 12);

	// VkPhysicalDeviceType
	public const uint32 DEVICE_TYPE_OTHER = 0, DEVICE_TYPE_INTEGRATED_GPU = 1, DEVICE_TYPE_DISCRETE_GPU = 2, DEVICE_TYPE_VIRTUAL_GPU = 3, DEVICE_TYPE_CPU = 4;

	// VkQueueFlagBits
	public const uint32 QUEUE_GRAPHICS = 1, QUEUE_COMPUTE = 2, QUEUE_TRANSFER = 4, QUEUE_SPARSE_BINDING = 8;

	// VkMemoryPropertyFlagBits
	public const uint32 MEM_DEVICE_LOCAL = 1, MEM_HOST_VISIBLE = 2, MEM_HOST_COHERENT = 4, MEM_HOST_CACHED = 8, MEM_LAZILY_ALLOCATED = 16;
	// VkMemoryHeapFlagBits
	public const uint32 HEAP_DEVICE_LOCAL = 1;

	// VkBufferUsageFlagBits
	public const uint32 BUF_TRANSFER_SRC = 1, BUF_TRANSFER_DST = 2, BUF_UNIFORM_TEXEL = 4, BUF_STORAGE_TEXEL = 8, BUF_UNIFORM = 16, BUF_STORAGE = 32,
		BUF_INDIRECT = 256;

	// VkDescriptorType (only buffers; images are added in stage 2)
	public const uint32 DESC_STORAGE_BUFFER = 7, DESC_UNIFORM_BUFFER = 6, DESC_STORAGE_IMAGE = 3, DESC_UNIFORM_TEXEL_BUFFER = 4;

	// VkFormat (texel buffer views)
	public const uint32 FORMAT_R8_UINT = 13, FORMAT_R16G16B16A16_UINT = 95;

	public const uint32 STAGE_COMPUTE = 0x20;

	// VkPipelineStageFlagBits (synchronization1)
	public const uint32 PIPE_TOP_OF_PIPE = 1, PIPE_DRAW_INDIRECT = 2, PIPE_COMPUTE_SHADER = 0x800, PIPE_TRANSFER = 0x1000,
		PIPE_BOTTOM_OF_PIPE = 0x2000, PIPE_HOST = 0x4000, PIPE_ALL_COMMANDS = 0x10000;
	// VkAccessFlagBits
	public const uint32 ACCESS_INDIRECT_COMMAND_READ = 1, ACCESS_SHADER_READ = 0x20, ACCESS_SHADER_WRITE = 0x40, ACCESS_TRANSFER_READ = 0x800,
		ACCESS_TRANSFER_WRITE = 0x1000, ACCESS_HOST_READ = 0x2000, ACCESS_HOST_WRITE = 0x4000, ACCESS_MEMORY_READ = 0x8000, ACCESS_MEMORY_WRITE = 0x10000;

	public const uint32 PIPELINE_BIND_POINT_COMPUTE = 1;
	public const uint32 COMMAND_BUFFER_LEVEL_PRIMARY = 0;
	public const uint32 COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT = 1;
	public const uint32 COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER = 2;
	public const uint32 QUERY_TYPE_TIMESTAMP = 2;
	public const uint32 SHARING_MODE_EXCLUSIVE = 0;

	// VkSubgroupFeatureFlagBits
	public const uint32 SUBGROUP_BASIC = 1, SUBGROUP_VOTE = 2, SUBGROUP_ARITHMETIC = 4, SUBGROUP_BALLOT = 8, SUBGROUP_SHUFFLE = 16,
		SUBGROUP_SHUFFLE_RELATIVE = 32, SUBGROUP_CLUSTERED = 64, SUBGROUP_QUAD = 128;

	// index of selected fields inside VkPhysicalDeviceFeatures (55 VkBool32, declaration order of vulkan_core.h)
	public const int FEAT_VERTEX_PIPELINE_STORES_AND_ATOMICS = 25, FEAT_FRAGMENT_STORES_AND_ATOMICS = 26,
		FEAT_STORAGE_IMAGE_READ_WITHOUT_FORMAT = 31, FEAT_STORAGE_IMAGE_WRITE_WITHOUT_FORMAT = 32,
		FEAT_SHADER_FLOAT64 = 39, FEAT_SHADER_INT64 = 40, FEAT_SHADER_INT16 = 41;

	public const uint64 WHOLE_SIZE = ~0UL;
	public const uint64 UINT64_MAX = ~0UL;

	public static StringView ResultName(int32 r)
	{
		switch (r)
		{
		case 0: return "VK_SUCCESS";
		case 1: return "VK_NOT_READY";
		case 2: return "VK_TIMEOUT";
		case 3: return "VK_EVENT_SET";
		case 4: return "VK_EVENT_RESET";
		case 5: return "VK_INCOMPLETE";
		case -1: return "VK_ERROR_OUT_OF_HOST_MEMORY";
		case -2: return "VK_ERROR_OUT_OF_DEVICE_MEMORY";
		case -3: return "VK_ERROR_INITIALIZATION_FAILED";
		case -4: return "VK_ERROR_DEVICE_LOST";
		case -5: return "VK_ERROR_MEMORY_MAP_FAILED";
		case -6: return "VK_ERROR_LAYER_NOT_PRESENT";
		case -7: return "VK_ERROR_EXTENSION_NOT_PRESENT";
		case -8: return "VK_ERROR_FEATURE_NOT_PRESENT";
		case -9: return "VK_ERROR_INCOMPATIBLE_DRIVER";
		case -10: return "VK_ERROR_TOO_MANY_OBJECTS";
		case -11: return "VK_ERROR_FORMAT_NOT_SUPPORTED";
		case -12: return "VK_ERROR_FRAGMENTED_POOL";
		case -13: return "VK_ERROR_UNKNOWN";
		case -1000069000: return "VK_ERROR_OUT_OF_POOL_MEMORY";
		case -1000072003: return "VK_ERROR_INVALID_EXTERNAL_HANDLE";
		case -1000161000: return "VK_ERROR_FRAGMENTATION";
		case -1000257000: return "VK_ERROR_INVALID_OPAQUE_CAPTURE_ADDRESS";
		case -1000000000: return "VK_ERROR_SURFACE_LOST_KHR";
		case -1000000001: return "VK_ERROR_NATIVE_WINDOW_IN_USE_KHR";
		case 1000001003: return "VK_SUBOPTIMAL_KHR";
		case -1000001004: return "VK_ERROR_OUT_OF_DATE_KHR";
		case -1000011001: return "VK_ERROR_VALIDATION_FAILED_EXT";
		case -1000012000: return "VK_ERROR_INVALID_SHADER_NV";
		case -1000255000: return "VK_ERROR_FULL_SCREEN_EXCLUSIVE_MODE_LOST_EXT";
		default: return "VK_RESULT_?";
		}
	}

	public static StringView ResultHint(int32 r)
	{
		switch (r)
		{
		case -1: return "host memory exhausted";
		case -2: return "GPU memory exhausted";
		case -3: return "driver initialisation failed (broken or missing driver / ICD)";
		case -4: return "device lost (GPU hang, reset, or driver crash)";
		case -5: return "memory map failed";
		case -6: return "requested layer is not installed";
		case -7: return "requested extension is not supported";
		case -8: return "requested feature is not supported";
		case -9: return "no compatible Vulkan driver (no ICD registered or the driver is too old)";
		case -10: return "too many objects of this type";
		case -1000069000: return "descriptor pool exhausted";
		default: return "";
		}
	}

	public static void AppendVersion(String s, uint32 v)
	{
		s.AppendF("{}.{}.{}", v >> 22, (v >> 12) & 0x3ff, v & 0xfff);
	}

	public static StringView DeviceTypeName(uint32 t)
	{
		switch (t)
		{
		case 0: return "other";
		case 1: return "integrated";
		case 2: return "discrete";
		case 3: return "virtual";
		case 4: return "cpu";
		default: return "?";
		}
	}
}

[CRepr] struct VkApplicationInfo
{
	public int32 sType;
	public void* pNext;
	public char8* pApplicationName;
	public uint32 applicationVersion;
	public char8* pEngineName;
	public uint32 engineVersion;
	public uint32 apiVersion;
}

[CRepr] struct VkInstanceCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public VkApplicationInfo* pApplicationInfo;
	public uint32 enabledLayerCount;
	public char8** ppEnabledLayerNames;
	public uint32 enabledExtensionCount;
	public char8** ppEnabledExtensionNames;
}

[CRepr] struct VkExtensionProperties
{
	public char8[256] extensionName;
	public uint32 specVersion;
}

[CRepr] struct VkLayerProperties
{
	public char8[256] layerName;
	public uint32 specVersion;
	public uint32 implementationVersion;
	public char8[256] description;
}

[CRepr] struct VkExtent3D
{
	public uint32 width, height, depth;
}

[CRepr] struct VkPhysicalDeviceLimits
{
	public uint32 maxImageDimension1D;
	public uint32 maxImageDimension2D;
	public uint32 maxImageDimension3D;
	public uint32 maxImageDimensionCube;
	public uint32 maxImageArrayLayers;
	public uint32 maxTexelBufferElements;
	public uint32 maxUniformBufferRange;
	public uint32 maxStorageBufferRange;
	public uint32 maxPushConstantsSize;
	public uint32 maxMemoryAllocationCount;
	public uint32 maxSamplerAllocationCount;
	public uint64 bufferImageGranularity;
	public uint64 sparseAddressSpaceSize;
	public uint32 maxBoundDescriptorSets;
	public uint32 maxPerStageDescriptorSamplers;
	public uint32 maxPerStageDescriptorUniformBuffers;
	public uint32 maxPerStageDescriptorStorageBuffers;
	public uint32 maxPerStageDescriptorSampledImages;
	public uint32 maxPerStageDescriptorStorageImages;
	public uint32 maxPerStageDescriptorInputAttachments;
	public uint32 maxPerStageResources;
	public uint32 maxDescriptorSetSamplers;
	public uint32 maxDescriptorSetUniformBuffers;
	public uint32 maxDescriptorSetUniformBuffersDynamic;
	public uint32 maxDescriptorSetStorageBuffers;
	public uint32 maxDescriptorSetStorageBuffersDynamic;
	public uint32 maxDescriptorSetSampledImages;
	public uint32 maxDescriptorSetStorageImages;
	public uint32 maxDescriptorSetInputAttachments;
	public uint32 maxVertexInputAttributes;
	public uint32 maxVertexInputBindings;
	public uint32 maxVertexInputAttributeOffset;
	public uint32 maxVertexInputBindingStride;
	public uint32 maxVertexOutputComponents;
	public uint32 maxTessellationGenerationLevel;
	public uint32 maxTessellationPatchSize;
	public uint32 maxTessellationControlPerVertexInputComponents;
	public uint32 maxTessellationControlPerVertexOutputComponents;
	public uint32 maxTessellationControlPerPatchOutputComponents;
	public uint32 maxTessellationControlTotalOutputComponents;
	public uint32 maxTessellationEvaluationInputComponents;
	public uint32 maxTessellationEvaluationOutputComponents;
	public uint32 maxGeometryShaderInvocations;
	public uint32 maxGeometryInputComponents;
	public uint32 maxGeometryOutputComponents;
	public uint32 maxGeometryOutputVertices;
	public uint32 maxGeometryTotalOutputComponents;
	public uint32 maxFragmentInputComponents;
	public uint32 maxFragmentOutputAttachments;
	public uint32 maxFragmentDualSrcAttachments;
	public uint32 maxFragmentCombinedOutputResources;
	public uint32 maxComputeSharedMemorySize;
	public uint32[3] maxComputeWorkGroupCount;
	public uint32 maxComputeWorkGroupInvocations;
	public uint32[3] maxComputeWorkGroupSize;
	public uint32 subPixelPrecisionBits;
	public uint32 subTexelPrecisionBits;
	public uint32 mipmapPrecisionBits;
	public uint32 maxDrawIndexedIndexValue;
	public uint32 maxDrawIndirectCount;
	public float maxSamplerLodBias;
	public float maxSamplerAnisotropy;
	public uint32 maxViewports;
	public uint32[2] maxViewportDimensions;
	public float[2] viewportBoundsRange;
	public uint32 viewportSubPixelBits;
	public uint minMemoryMapAlignment; // size_t
	public uint64 minTexelBufferOffsetAlignment;
	public uint64 minUniformBufferOffsetAlignment;
	public uint64 minStorageBufferOffsetAlignment;
	public int32 minTexelOffset;
	public uint32 maxTexelOffset;
	public int32 minTexelGatherOffset;
	public uint32 maxTexelGatherOffset;
	public float minInterpolationOffset;
	public float maxInterpolationOffset;
	public uint32 subPixelInterpolationOffsetBits;
	public uint32 maxFramebufferWidth;
	public uint32 maxFramebufferHeight;
	public uint32 maxFramebufferLayers;
	public uint32 framebufferColorSampleCounts;
	public uint32 framebufferDepthSampleCounts;
	public uint32 framebufferStencilSampleCounts;
	public uint32 framebufferNoAttachmentsSampleCounts;
	public uint32 maxColorAttachments;
	public uint32 sampledImageColorSampleCounts;
	public uint32 sampledImageIntegerSampleCounts;
	public uint32 sampledImageDepthSampleCounts;
	public uint32 sampledImageStencilSampleCounts;
	public uint32 storageImageSampleCounts;
	public uint32 maxSampleMaskWords;
	public uint32 timestampComputeAndGraphics;
	public float timestampPeriod;
	public uint32 maxClipDistances;
	public uint32 maxCullDistances;
	public uint32 maxCombinedClipAndCullDistances;
	public uint32 discreteQueuePriorities;
	public float[2] pointSizeRange;
	public float[2] lineWidthRange;
	public float pointSizeGranularity;
	public float lineWidthGranularity;
	public uint32 strictLines;
	public uint32 standardSampleLocations;
	public uint64 optimalBufferCopyOffsetAlignment;
	public uint64 optimalBufferCopyRowPitchAlignment;
	public uint64 nonCoherentAtomSize;
}

[CRepr] struct VkPhysicalDeviceSparseProperties
{
	public uint32 residencyStandard2DBlockShape;
	public uint32 residencyStandard2DMultisampleBlockShape;
	public uint32 residencyStandard3DBlockShape;
	public uint32 residencyAlignedMipSize;
	public uint32 residencyNonResidentStrict;
}

[CRepr] struct VkPhysicalDeviceProperties
{
	public uint32 apiVersion;
	public uint32 driverVersion;
	public uint32 vendorID;
	public uint32 deviceID;
	public uint32 deviceType;
	public char8[256] deviceName;
	public uint8[16] pipelineCacheUUID;
	public VkPhysicalDeviceLimits limits;
	public VkPhysicalDeviceSparseProperties sparseProperties;
}

[CRepr] struct VkPhysicalDeviceFeatures
{
	public uint32[55] f; // 55 consecutive VkBool32, see VkConst.FEAT_*
}

[CRepr] struct VkQueueFamilyProperties
{
	public uint32 queueFlags;
	public uint32 queueCount;
	public uint32 timestampValidBits;
	public VkExtent3D minImageTransferGranularity;
}

[CRepr] struct VkMemoryType
{
	public uint32 propertyFlags;
	public uint32 heapIndex;
}

[CRepr] struct VkMemoryHeap
{
	public uint64 size;
	public uint32 flags;
}

[CRepr] struct VkPhysicalDeviceMemoryProperties
{
	public uint32 memoryTypeCount;
	public VkMemoryType[32] memoryTypes;
	public uint32 memoryHeapCount;
	public VkMemoryHeap[16] memoryHeaps;
}

[CRepr] struct VkPhysicalDeviceFeatures2
{
	public int32 sType;
	public void* pNext;
	public VkPhysicalDeviceFeatures features;
}

[CRepr] struct VkPhysicalDeviceProperties2
{
	public int32 sType;
	public void* pNext;
	public VkPhysicalDeviceProperties properties;
}

[CRepr] struct VkPhysicalDevice16BitStorageFeatures
{
	public int32 sType;
	public void* pNext;
	public uint32 storageBuffer16BitAccess;
	public uint32 uniformAndStorageBuffer16BitAccess;
	public uint32 storagePushConstant16;
	public uint32 storageInputOutput16;
}

[CRepr] struct VkPhysicalDevice8BitStorageFeatures
{
	public int32 sType;
	public void* pNext;
	public uint32 storageBuffer8BitAccess;
	public uint32 uniformAndStorageBuffer8BitAccess;
	public uint32 storagePushConstant8;
}

[CRepr] struct VkPhysicalDeviceShaderFloat16Int8Features
{
	public int32 sType;
	public void* pNext;
	public uint32 shaderFloat16;
	public uint32 shaderInt8;
}

[CRepr] struct VkPhysicalDeviceTimelineSemaphoreFeatures
{
	public int32 sType;
	public void* pNext;
	public uint32 timelineSemaphore;
}

[CRepr] struct VkPhysicalDeviceSubgroupSizeControlFeatures
{
	public int32 sType;
	public void* pNext;
	public uint32 subgroupSizeControl;
	public uint32 computeFullSubgroups;
}

[CRepr] struct VkPhysicalDeviceSubgroupSizeControlProperties
{
	public int32 sType;
	public void* pNext;
	public uint32 minSubgroupSize;
	public uint32 maxSubgroupSize;
	public uint32 maxComputeWorkgroupSubgroups;
	public uint32 requiredSubgroupSizeStages;
}

[CRepr] struct VkPhysicalDeviceSubgroupProperties
{
	public int32 sType;
	public void* pNext;
	public uint32 subgroupSize;
	public uint32 supportedStages;
	public uint32 supportedOperations;
	public uint32 quadOperationsInAllStages;
}

[CRepr] struct VkConformanceVersion
{
	public uint8 major, minor, subminor, patch;
}

[CRepr] struct VkPhysicalDeviceDriverProperties
{
	public int32 sType;
	public void* pNext;
	public uint32 driverID;
	public char8[256] driverName;
	public char8[256] driverInfo;
	public VkConformanceVersion conformanceVersion;
}

[CRepr] struct VkPhysicalDeviceExternalMemoryHostProperties
{
	public int32 sType;
	public void* pNext;
	public uint64 minImportedHostPointerAlignment;
}

[CRepr] struct VkDeviceQueueCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 queueFamilyIndex;
	public uint32 queueCount;
	public float* pQueuePriorities;
}

[CRepr] struct VkDeviceCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 queueCreateInfoCount;
	public VkDeviceQueueCreateInfo* pQueueCreateInfos;
	public uint32 enabledLayerCount;
	public char8** ppEnabledLayerNames;
	public uint32 enabledExtensionCount;
	public char8** ppEnabledExtensionNames;
	public VkPhysicalDeviceFeatures* pEnabledFeatures;
}

[CRepr] struct VkBufferCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint64 size;
	public uint32 usage;
	public uint32 sharingMode;
	public uint32 queueFamilyIndexCount;
	public uint32* pQueueFamilyIndices;
}

[CRepr] struct VkMemoryRequirements
{
	public uint64 size;
	public uint64 alignment;
	public uint32 memoryTypeBits;
}

[CRepr] struct VkMemoryAllocateInfo
{
	public int32 sType;
	public void* pNext;
	public uint64 allocationSize;
	public uint32 memoryTypeIndex;
}

[CRepr] struct VkImportMemoryHostPointerInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 handleType;
	public void* pHostPointer;
}

[CRepr] struct VkMemoryHostPointerProperties
{
	public int32 sType;
	public void* pNext;
	public uint32 memoryTypeBits;
}

[CRepr] struct VkExternalMemoryBufferCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 handleTypes;
}

[CRepr] struct VkMappedMemoryRange
{
	public int32 sType;
	public void* pNext;
	public uint64 memory;
	public uint64 offset;
	public uint64 size;
}

[CRepr] struct VkShaderModuleCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint codeSize; // size_t, in BYTES
	public uint32* pCode;
}

[CRepr] struct VkDescriptorSetLayoutBinding
{
	public uint32 binding;
	public uint32 descriptorType;
	public uint32 descriptorCount;
	public uint32 stageFlags;
	public uint64* pImmutableSamplers;
}

[CRepr] struct VkDescriptorSetLayoutCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 bindingCount;
	public VkDescriptorSetLayoutBinding* pBindings;
}

[CRepr] struct VkPushConstantRange
{
	public uint32 stageFlags;
	public uint32 offset;
	public uint32 size;
}

[CRepr] struct VkPipelineLayoutCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 setLayoutCount;
	public uint64* pSetLayouts;
	public uint32 pushConstantRangeCount;
	public VkPushConstantRange* pPushConstantRanges;
}

[CRepr] struct VkSpecializationMapEntry
{
	public uint32 constantID;
	public uint32 offset;
	public uint size; // size_t
}

[CRepr] struct VkSpecializationInfo
{
	public uint32 mapEntryCount;
	public VkSpecializationMapEntry* pMapEntries;
	public uint dataSize; // size_t
	public void* pData;
}

[CRepr] struct VkPipelineShaderStageCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 stage;
	public uint64 module;
	public char8* pName;
	public VkSpecializationInfo* pSpecializationInfo;
}

[CRepr] struct VkComputePipelineCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public VkPipelineShaderStageCreateInfo stage;
	public uint64 layout;
	public uint64 basePipelineHandle;
	public int32 basePipelineIndex;
}

[CRepr] struct VkBufferViewCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint64 buffer;
	public uint32 format;
	public uint64 offset;
	public uint64 range;
}

[CRepr] struct VkDescriptorPoolSize
{
	public uint32 type;
	public uint32 descriptorCount;
}

[CRepr] struct VkDescriptorPoolCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 maxSets;
	public uint32 poolSizeCount;
	public VkDescriptorPoolSize* pPoolSizes;
}

[CRepr] struct VkDescriptorSetAllocateInfo
{
	public int32 sType;
	public void* pNext;
	public uint64 descriptorPool;
	public uint32 descriptorSetCount;
	public uint64* pSetLayouts;
}

[CRepr] struct VkDescriptorBufferInfo
{
	public uint64 buffer;
	public uint64 offset;
	public uint64 range;
}

[CRepr] struct VkWriteDescriptorSet
{
	public int32 sType;
	public void* pNext;
	public uint64 dstSet;
	public uint32 dstBinding;
	public uint32 dstArrayElement;
	public uint32 descriptorCount;
	public uint32 descriptorType;
	public void* pImageInfo;
	public VkDescriptorBufferInfo* pBufferInfo;
	public uint64* pTexelBufferView;
}

[CRepr] struct VkCommandPoolCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 queueFamilyIndex;
}

[CRepr] struct VkCommandBufferAllocateInfo
{
	public int32 sType;
	public void* pNext;
	public uint64 commandPool;
	public uint32 level;
	public uint32 commandBufferCount;
}

[CRepr] struct VkCommandBufferBeginInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public void* pInheritanceInfo;
}

[CRepr] struct VkSubmitInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 waitSemaphoreCount;
	public uint64* pWaitSemaphores;
	public uint32* pWaitDstStageMask;
	public uint32 commandBufferCount;
	public void** pCommandBuffers;
	public uint32 signalSemaphoreCount;
	public uint64* pSignalSemaphores;
}

[CRepr] struct VkFenceCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
}

[CRepr] struct VkQueryPoolCreateInfo
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 queryType;
	public uint32 queryCount;
	public uint32 pipelineStatistics;
}

[CRepr] struct VkMemoryBarrier
{
	public int32 sType;
	public void* pNext;
	public uint32 srcAccessMask;
	public uint32 dstAccessMask;
}

[CRepr] struct VkDebugUtilsMessengerCreateInfoEXT
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public uint32 messageSeverity;
	public uint32 messageType;
	public void* pfnUserCallback;
	public void* pUserData;
}

[CRepr] struct VkDebugUtilsMessengerCallbackDataEXT
{
	public int32 sType;
	public void* pNext;
	public uint32 flags;
	public char8* pMessageIdName;
	public int32 messageIdNumber;
	public char8* pMessage;
	public uint32 queueLabelCount;
	public void* pQueueLabels;
	public uint32 cmdBufLabelCount;
	public void* pCmdBufLabels;
	public uint32 objectCount;
	public void* pObjects;
}

[CRepr] struct VkBufferCopy
{
	public uint64 srcOffset;
	public uint64 dstOffset;
	public uint64 size;
}
