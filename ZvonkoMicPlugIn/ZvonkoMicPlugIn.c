// ZvonkoMicPlugIn — Core Audio AudioServerPlugIn виртуального микрофона «Zvonko Microphone».
//
// Написан по документации Apple (CoreAudio/AudioServerPlugIn.h). Код BlackHole (GPL-3) не использован.
//
// Плагин создаёт два устройства с общими часами:
//   - «Zvonko Microphone Feed» — скрытое устройство вывода, в него пишет только приложение (по UID);
//   - «Zvonko Microphone» — видимый микрофон, его выбирают в звонке.
// Звук между ними идёт через кольцевой буфер внутри плагина: сэмпл, записанный в Feed в момент T
// (по общим часам), микрофон отдаёт в момент T. Пока приложение не пишет, микрофон отдаёт тишину.
//
// Имена и UID задаются при сборке (ZVONKO_*), чтобы у отдельного приложения Zvonko был свой микрофон.

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <math.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <string.h>

// MARK: - Имена

#ifndef ZVONKO_DEVICE_NAME
#define ZVONKO_DEVICE_NAME "Zvonko Microphone"
#endif
#ifndef ZVONKO_DEVICE_UID
#define ZVONKO_DEVICE_UID "io.github.nullisone.zvonko.microphone"
#endif
#ifndef ZVONKO_FEED_NAME
#define ZVONKO_FEED_NAME "Zvonko Microphone Feed"
#endif
#ifndef ZVONKO_FEED_UID
#define ZVONKO_FEED_UID "io.github.nullisone.zvonko.microphone.feed"
#endif
#ifndef ZVONKO_MODEL_UID
#define ZVONKO_MODEL_UID "io.github.nullisone.zvonko.microphone.model"
#endif
#ifndef ZVONKO_MANUFACTURER
#define ZVONKO_MANUFACTURER "Zvonko"
#endif

// MARK: - Объекты и формат

enum {
    kObjectPlugIn = kAudioObjectPlugInObject,
    kObjectMic = 2,
    kObjectMicStream = 3,
    kObjectFeed = 4,
    kObjectFeedStream = 5,
    /// Регулятор громкости и mute входа «Zvonko Microphone»: без них Zoom держит ползунок «Input volume» серым.
    kObjectMicVolume = 6,
    kObjectMicMute = 7,
};

/// Громкость входа: шкала Zoom и «Звука» в Системных настройках — скаляр 0…1, в dB — от −60 до 0.
/// Кривая: усиление = скаляр², то есть dB = 40·log10(скаляр). Скаляр 1 — 0 dB, сигнал без изменений.
static const Float32 kVolumeMinDB = -60.0f;
static const Float32 kVolumeMaxDB = 0.0f;

static const Float64 kSampleRate = 48000.0;
static const UInt32 kChannels = 2;
static const UInt32 kBytesPerFrame = sizeof(Float32) * 2;
/// Кольцо — 1,36 с при 48 кГц; степень двойки, чтобы индекс считался маской.
#define kRingFrames 65536u
/// Период нулевых отметок времени (кадров).
static const UInt32 kZeroTimeStampPeriod = kRingFrames;
/// Общий домен часов: HAL знает, что у микрофона и Feed одни часы.
static const UInt32 kClockDomain = 0x5A564B4F; // 'ZVKO'

// MARK: - Состояние

static AudioServerPlugInHostRef gHost = NULL;
static atomic_uint gRefCount = 1;

/// Свойства и счётчики запусков; не на потоке звука.
static os_unfair_lock gStateLock = OS_UNFAIR_LOCK_INIT;
static UInt32 gIOCount[2] = { 0, 0 }; // [0] — микрофон, [1] — Feed
static Boolean gStreamActive[2] = { true, true };

/// Громкость (скаляр 0…1) и mute входа; читаются на потоке звука, поэтому атомарные.
static _Atomic Float32 gVolumeScalar = 1.0f;
static _Atomic UInt32 gMute = 0;

/// Общие часы обоих устройств: момент нулевого сэмпла и тики хоста на кадр.
static _Atomic UInt64 gAnchorHostTime = 0;
static Float64 gHostTicksPerFrame = 0;

/// Кольцо стерео Float32 по времени сэмпла. `gWriteEnd` — время сэмпла сразу после последней записи
/// (−1 — ничего не писали с запуска часов). Короткий замок: запись и чтение — memcpy пары блоков.
static os_unfair_lock gRingLock = OS_UNFAIR_LOCK_INIT;
static Float32 gRing[kRingFrames * 2];
static Float64 gWriteEnd = -1;

// MARK: - Объявления

static HRESULT ZvonkoQueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface);
static ULONG ZvonkoAddRef(void* inDriver);
static ULONG ZvonkoRelease(void* inDriver);
static OSStatus ZvonkoInitialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost);
static OSStatus ZvonkoCreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                   const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID);
static OSStatus ZvonkoDestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID);
static OSStatus ZvonkoAddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus ZvonkoRemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                         const AudioServerPlugInClientInfo* inClientInfo);
static OSStatus ZvonkoPerformConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                 UInt64 inChangeAction, void* inChangeInfo);
static OSStatus ZvonkoAbortConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                               UInt64 inChangeAction, void* inChangeInfo);
static Boolean ZvonkoHasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                 const AudioObjectPropertyAddress* inAddress);
static OSStatus ZvonkoIsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                         const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable);
static OSStatus ZvonkoGetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                          const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                          const void* inQualifierData, UInt32* outDataSize);
static OSStatus ZvonkoGetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                      const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize,
                                      void* outData);
static OSStatus ZvonkoSetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                      const void* inQualifierData, UInt32 inDataSize, const void* inData);
static OSStatus ZvonkoStartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus ZvonkoStopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID);
static OSStatus ZvonkoGetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                       UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime, UInt64* outSeed);
static OSStatus ZvonkoWillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                        UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo,
                                        Boolean* outWillDoInPlace);
static OSStatus ZvonkoBeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                       UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                       const AudioServerPlugInIOCycleInfo* inIOCycleInfo);
static OSStatus ZvonkoDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                    UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
                                    void* ioMainBuffer, void* ioSecondaryBuffer);
static OSStatus ZvonkoEndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                     const AudioServerPlugInIOCycleInfo* inIOCycleInfo);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    ZvonkoQueryInterface,
    ZvonkoAddRef,
    ZvonkoRelease,
    ZvonkoInitialize,
    ZvonkoCreateDevice,
    ZvonkoDestroyDevice,
    ZvonkoAddDeviceClient,
    ZvonkoRemoveDeviceClient,
    ZvonkoPerformConfigurationChange,
    ZvonkoAbortConfigurationChange,
    ZvonkoHasProperty,
    ZvonkoIsPropertySettable,
    ZvonkoGetPropertyDataSize,
    ZvonkoGetPropertyData,
    ZvonkoSetPropertyData,
    ZvonkoStartIO,
    ZvonkoStopIO,
    ZvonkoGetZeroTimeStamp,
    ZvonkoWillDoIOOperation,
    ZvonkoBeginIOOperation,
    ZvonkoDoIOOperation,
    ZvonkoEndIOOperation,
};
static AudioServerPlugInDriverInterface* gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

// MARK: - Фабрика

/// Имя функции указано в Info.plist (CFPlugInFactories).
void* ZvonkoMicPlugIn_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID);

void* ZvonkoMicPlugIn_Create(CFAllocatorRef inAllocator, CFUUIDRef inRequestedTypeUUID) {
    (void)inAllocator;
    if (CFEqual(inRequestedTypeUUID, kAudioServerPlugInTypeUUID)) {
        return gDriverRef;
    }
    return NULL;
}

// MARK: - IUnknown

static HRESULT ZvonkoQueryInterface(void* inDriver, REFIID inUUID, LPVOID* outInterface) {
    if (inDriver != gDriverRef || outInterface == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (requested == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    HRESULT result = E_NOINTERFACE;
    if (CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID)) {
        atomic_fetch_add(&gRefCount, 1);
        *outInterface = gDriverRef;
        result = S_OK;
    }
    CFRelease(requested);
    return result;
}

static ULONG ZvonkoAddRef(void* inDriver) {
    if (inDriver != gDriverRef) {
        return 0;
    }
    return atomic_fetch_add(&gRefCount, 1) + 1;
}

static ULONG ZvonkoRelease(void* inDriver) {
    if (inDriver != gDriverRef) {
        return 0;
    }
    // Драйвер статический и живёт, пока живёт coreaudiod: счётчик ниже нуля не опускаем.
    UInt32 current = atomic_load(&gRefCount);
    while (current > 0 && !atomic_compare_exchange_weak(&gRefCount, &current, current - 1)) {
    }
    return current > 0 ? current - 1 : 0;
}

// MARK: - Жизненный цикл

static OSStatus ZvonkoInitialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    if (inDriver != gDriverRef) {
        return kAudioHardwareBadObjectError;
    }
    gHost = inHost;
    mach_timebase_info_data_t timebase;
    mach_timebase_info(&timebase);
    Float64 hostTicksPerSecond = 1.0e9 * (Float64)timebase.denom / (Float64)timebase.numer;
    gHostTicksPerFrame = hostTicksPerSecond / kSampleRate;
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoCreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription,
                                   const AudioServerPlugInClientInfo* inClientInfo, AudioObjectID* outDeviceObjectID) {
    (void)inDriver; (void)inDescription; (void)inClientInfo; (void)outDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus ZvonkoDestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    (void)inDriver; (void)inDeviceObjectID;
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus ZvonkoAddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                      const AudioServerPlugInClientInfo* inClientInfo) {
    (void)inClientInfo;
    if (inDriver != gDriverRef) {
        return kAudioHardwareBadObjectError;
    }
    return (inDeviceObjectID == kObjectMic || inDeviceObjectID == kObjectFeed) ? kAudioHardwareNoError
                                                                              : kAudioHardwareBadObjectError;
}

static OSStatus ZvonkoRemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                         const AudioServerPlugInClientInfo* inClientInfo) {
    return ZvonkoAddDeviceClient(inDriver, inDeviceObjectID, inClientInfo);
}

static OSStatus ZvonkoPerformConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                                 UInt64 inChangeAction, void* inChangeInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoAbortConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                               UInt64 inChangeAction, void* inChangeInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inChangeAction; (void)inChangeInfo;
    return kAudioHardwareNoError;
}

// MARK: - Свойства: помощники

/// Свойство отдаётся одной функцией: с `outData == NULL` — только размер.
#define ZVONKO_VALUE(type, value)                                  \
    do {                                                           \
        if (outData != NULL) {                                     \
            if (inDataSize < sizeof(type)) {                       \
                return kAudioHardwareBadPropertySizeError;         \
            }                                                      \
            *(type*)outData = (value);                             \
        }                                                          \
        *outDataSize = sizeof(type);                               \
        return kAudioHardwareNoError;                              \
    } while (0)

static OSStatus CopyObjectList(const AudioObjectID* list, UInt32 count, UInt32 inDataSize, UInt32* outDataSize,
                               void* outData) {
    if (outData == NULL) {
        *outDataSize = count * (UInt32)sizeof(AudioObjectID);
        return kAudioHardwareNoError;
    }
    UInt32 fits = inDataSize / (UInt32)sizeof(AudioObjectID);
    UInt32 copied = count < fits ? count : fits;
    if (copied > 0) {
        memcpy(outData, list, copied * sizeof(AudioObjectID));
    }
    *outDataSize = copied * (UInt32)sizeof(AudioObjectID);
    return kAudioHardwareNoError;
}

static AudioStreamBasicDescription StreamFormat(void) {
    AudioStreamBasicDescription format = { 0 };
    format.mSampleRate = kSampleRate;
    format.mFormatID = kAudioFormatLinearPCM;
    format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    format.mBytesPerPacket = kBytesPerFrame;
    format.mFramesPerPacket = 1;
    format.mBytesPerFrame = kBytesPerFrame;
    format.mChannelsPerFrame = kChannels;
    format.mBitsPerChannel = 32;
    return format;
}

static Boolean IsDevice(AudioObjectID objectID) {
    return objectID == kObjectMic || objectID == kObjectFeed;
}

static Boolean IsControl(AudioObjectID objectID) {
    return objectID == kObjectMicVolume || objectID == kObjectMicMute;
}

static Float32 ClampScalar(Float32 scalar) {
    return scalar < 0 ? 0 : (scalar > 1 ? 1 : scalar);
}

static Float32 ScalarToDecibels(Float32 scalar) {
    scalar = ClampScalar(scalar);
    if (scalar <= 0) {
        return kVolumeMinDB;
    }
    Float32 db = 40.0f * log10f(scalar);
    return db < kVolumeMinDB ? kVolumeMinDB : db;
}

static Float32 DecibelsToScalar(Float32 db) {
    if (db <= kVolumeMinDB) {
        return 0;
    }
    if (db >= kVolumeMaxDB) {
        return 1;
    }
    return powf(10.0f, db / 40.0f);
}

static Boolean IsStream(AudioObjectID objectID) {
    return objectID == kObjectMicStream || objectID == kObjectFeedStream;
}

static int DeviceIndex(AudioObjectID deviceID) {
    return deviceID == kObjectMic ? 0 : 1;
}

/// UID → устройство: `TranslateUIDToDevice` и поиск приложением.
static AudioObjectID DeviceForUID(CFStringRef uid) {
    if (uid == NULL) {
        return kAudioObjectUnknown;
    }
    if (CFStringCompare(uid, CFSTR(ZVONKO_DEVICE_UID), 0) == kCFCompareEqualTo) {
        return kObjectMic;
    }
    if (CFStringCompare(uid, CFSTR(ZVONKO_FEED_UID), 0) == kCFCompareEqualTo) {
        return kObjectFeed;
    }
    return kAudioObjectUnknown;
}

// MARK: - Свойства: объект плагина

static OSStatus PlugInProperty(const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                               const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize, void* outData) {
    static const AudioObjectID devices[] = { kObjectMic, kObjectFeed };
    switch (inAddress->mSelector) {
    case kAudioObjectPropertyBaseClass:
        ZVONKO_VALUE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        ZVONKO_VALUE(AudioClassID, kAudioPlugInClassID);
    case kAudioObjectPropertyOwner:
        ZVONKO_VALUE(AudioObjectID, kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer:
        ZVONKO_VALUE(CFStringRef, CFSTR(ZVONKO_MANUFACTURER));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList:
        return CopyObjectList(devices, 2, inDataSize, outDataSize, outData);
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        CFStringRef uid = NULL;
        if (inQualifierData != NULL && inQualifierDataSize == sizeof(CFStringRef)) {
            uid = *(const CFStringRef*)inQualifierData;
        }
        ZVONKO_VALUE(AudioObjectID, DeviceForUID(uid));
    }
    case kAudioPlugInPropertyResourceBundle:
        ZVONKO_VALUE(CFStringRef, CFSTR(""));
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

// MARK: - Свойства: устройства

static OSStatus DeviceProperty(AudioObjectID deviceID, const AudioObjectPropertyAddress* inAddress, UInt32 inDataSize,
                               UInt32* outDataSize, void* outData) {
    const Boolean isMic = deviceID == kObjectMic;
    const AudioObjectID stream = isMic ? kObjectMicStream : kObjectFeedStream;
    const AudioObjectPropertyScope streamScope = isMic ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput;
    const Boolean scopeHasStream = inAddress->mScope == kAudioObjectPropertyScopeGlobal || inAddress->mScope == streamScope;

    switch (inAddress->mSelector) {
    case kAudioObjectPropertyBaseClass:
        ZVONKO_VALUE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        ZVONKO_VALUE(AudioClassID, kAudioDeviceClassID);
    case kAudioObjectPropertyOwner:
        ZVONKO_VALUE(AudioObjectID, kObjectPlugIn);
    case kAudioObjectPropertyName:
        ZVONKO_VALUE(CFStringRef, isMic ? CFSTR(ZVONKO_DEVICE_NAME) : CFSTR(ZVONKO_FEED_NAME));
    case kAudioObjectPropertyManufacturer:
        ZVONKO_VALUE(CFStringRef, CFSTR(ZVONKO_MANUFACTURER));
    case kAudioDevicePropertyDeviceUID:
        ZVONKO_VALUE(CFStringRef, isMic ? CFSTR(ZVONKO_DEVICE_UID) : CFSTR(ZVONKO_FEED_UID));
    case kAudioDevicePropertyModelUID:
        ZVONKO_VALUE(CFStringRef, CFSTR(ZVONKO_MODEL_UID));
    case kAudioObjectPropertyOwnedObjects: {
        // Микрофону принадлежат поток и регуляторы входа, Feed — только поток.
        const AudioObjectID owned[] = { stream, kObjectMicVolume, kObjectMicMute };
        UInt32 count = scopeHasStream ? (isMic ? 3 : 1) : 0;
        return CopyObjectList(owned, count, inDataSize, outDataSize, outData);
    }
    case kAudioDevicePropertyStreams:
        return CopyObjectList(&stream, scopeHasStream ? 1 : 0, inDataSize, outDataSize, outData);
    case kAudioObjectPropertyControlList: {
        const AudioObjectID controls[] = { kObjectMicVolume, kObjectMicMute };
        return CopyObjectList(controls, isMic ? 2 : 0, inDataSize, outDataSize, outData);
    }
    case kAudioDevicePropertyTransportType:
        ZVONKO_VALUE(UInt32, kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyRelatedDevices:
        return CopyObjectList(&deviceID, 1, inDataSize, outDataSize, outData);
    case kAudioDevicePropertyClockDomain:
        ZVONKO_VALUE(UInt32, kClockDomain);
    case kAudioDevicePropertyClockIsStable:
        ZVONKO_VALUE(UInt32, 1);
    case kAudioDevicePropertyDeviceIsAlive:
        ZVONKO_VALUE(UInt32, 1);
    case kAudioDevicePropertyDeviceIsRunning: {
        os_unfair_lock_lock(&gStateLock);
        UInt32 running = gIOCount[DeviceIndex(deviceID)] > 0 ? 1 : 0;
        os_unfair_lock_unlock(&gStateLock);
        ZVONKO_VALUE(UInt32, running);
    }
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        // Микрофон можно сделать входом по умолчанию; Feed — никогда.
        ZVONKO_VALUE(UInt32, (isMic && inAddress->mScope == kAudioObjectPropertyScopeInput) ? 1 : 0);
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        ZVONKO_VALUE(UInt32, 0);
    case kAudioDevicePropertyLatency:
    case kAudioDevicePropertySafetyOffset:
        ZVONKO_VALUE(UInt32, 0);
    case kAudioDevicePropertyNominalSampleRate:
        ZVONKO_VALUE(Float64, kSampleRate);
    case kAudioDevicePropertyAvailableNominalSampleRates: {
        AudioValueRange range = { kSampleRate, kSampleRate };
        ZVONKO_VALUE(AudioValueRange, range);
    }
    case kAudioDevicePropertyIsHidden:
        ZVONKO_VALUE(UInt32, isMic ? 0 : 1);
    case kAudioDevicePropertyZeroTimeStampPeriod:
        ZVONKO_VALUE(UInt32, kZeroTimeStampPeriod);
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        const UInt32 size = 2 * (UInt32)sizeof(UInt32);
        if (outData != NULL) {
            if (inDataSize < size) {
                return kAudioHardwareBadPropertySizeError;
            }
            ((UInt32*)outData)[0] = 1;
            ((UInt32*)outData)[1] = 2;
        }
        *outDataSize = size;
        return kAudioHardwareNoError;
    }
    case kAudioDevicePropertyPreferredChannelLayout: {
        const UInt32 size = (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions)
                                     + kChannels * sizeof(AudioChannelDescription));
        if (outData != NULL) {
            if (inDataSize < size) {
                return kAudioHardwareBadPropertySizeError;
            }
            AudioChannelLayout* layout = (AudioChannelLayout*)outData;
            memset(layout, 0, size);
            layout->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
            layout->mNumberChannelDescriptions = kChannels;
            layout->mChannelDescriptions[0].mChannelLabel = kAudioChannelLabel_Left;
            layout->mChannelDescriptions[1].mChannelLabel = kAudioChannelLabel_Right;
        }
        *outDataSize = size;
        return kAudioHardwareNoError;
    }
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

// MARK: - Свойства: потоки

static OSStatus StreamProperty(AudioObjectID streamID, const AudioObjectPropertyAddress* inAddress, UInt32 inDataSize,
                               UInt32* outDataSize, void* outData) {
    const Boolean isMic = streamID == kObjectMicStream;
    switch (inAddress->mSelector) {
    case kAudioObjectPropertyBaseClass:
        ZVONKO_VALUE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        ZVONKO_VALUE(AudioClassID, kAudioStreamClassID);
    case kAudioObjectPropertyOwner:
        ZVONKO_VALUE(AudioObjectID, isMic ? kObjectMic : kObjectFeed);
    case kAudioObjectPropertyOwnedObjects:
        return CopyObjectList(NULL, 0, inDataSize, outDataSize, outData);
    case kAudioStreamPropertyIsActive: {
        os_unfair_lock_lock(&gStateLock);
        UInt32 active = gStreamActive[isMic ? 0 : 1] ? 1 : 0;
        os_unfair_lock_unlock(&gStateLock);
        ZVONKO_VALUE(UInt32, active);
    }
    case kAudioStreamPropertyDirection:
        ZVONKO_VALUE(UInt32, isMic ? 1 : 0);
    case kAudioStreamPropertyTerminalType:
        ZVONKO_VALUE(UInt32, isMic ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
    case kAudioStreamPropertyStartingChannel:
        ZVONKO_VALUE(UInt32, 1);
    case kAudioStreamPropertyLatency:
        ZVONKO_VALUE(UInt32, 0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
        ZVONKO_VALUE(AudioStreamBasicDescription, StreamFormat());
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats: {
        AudioStreamRangedDescription ranged;
        ranged.mFormat = StreamFormat();
        ranged.mSampleRateRange.mMinimum = kSampleRate;
        ranged.mSampleRateRange.mMaximum = kSampleRate;
        ZVONKO_VALUE(AudioStreamRangedDescription, ranged);
    }
    default:
        return kAudioHardwareUnknownPropertyError;
    }
}

// MARK: - Свойства: регуляторы входа

static OSStatus ControlProperty(AudioObjectID controlID, const AudioObjectPropertyAddress* inAddress, UInt32 inDataSize,
                                UInt32* outDataSize, void* outData) {
    const Boolean isVolume = controlID == kObjectMicVolume;
    switch (inAddress->mSelector) {
    case kAudioObjectPropertyBaseClass:
        ZVONKO_VALUE(AudioClassID, isVolume ? kAudioLevelControlClassID : kAudioBooleanControlClassID);
    case kAudioObjectPropertyClass:
        ZVONKO_VALUE(AudioClassID, isVolume ? kAudioVolumeControlClassID : kAudioMuteControlClassID);
    case kAudioObjectPropertyOwner:
        ZVONKO_VALUE(AudioObjectID, kObjectMic);
    case kAudioObjectPropertyOwnedObjects:
        return CopyObjectList(NULL, 0, inDataSize, outDataSize, outData);
    case kAudioControlPropertyScope:
        ZVONKO_VALUE(AudioObjectPropertyScope, kAudioObjectPropertyScopeInput);
    case kAudioControlPropertyElement:
        ZVONKO_VALUE(AudioObjectPropertyElement, kAudioObjectPropertyElementMain);
    default:
        break;
    }
    if (isVolume) {
        switch (inAddress->mSelector) {
        case kAudioLevelControlPropertyScalarValue:
            ZVONKO_VALUE(Float32, atomic_load(&gVolumeScalar));
        case kAudioLevelControlPropertyDecibelValue:
            ZVONKO_VALUE(Float32, ScalarToDecibels(atomic_load(&gVolumeScalar)));
        case kAudioLevelControlPropertyDecibelRange: {
            AudioValueRange range = { kVolumeMinDB, kVolumeMaxDB };
            ZVONKO_VALUE(AudioValueRange, range);
        }
        case kAudioLevelControlPropertyConvertScalarToDecibels:
            // Значение на входе лежит в том же буфере, что и ответ.
            ZVONKO_VALUE(Float32, ScalarToDecibels(*(Float32*)outData));
        case kAudioLevelControlPropertyConvertDecibelsToScalar:
            ZVONKO_VALUE(Float32, DecibelsToScalar(*(Float32*)outData));
        default:
            return kAudioHardwareUnknownPropertyError;
        }
    }
    if (inAddress->mSelector == kAudioBooleanControlPropertyValue) {
        ZVONKO_VALUE(UInt32, atomic_load(&gMute) ? 1 : 0);
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus GetProperty(AudioObjectID inObjectID, const AudioObjectPropertyAddress* inAddress,
                            UInt32 inQualifierDataSize, const void* inQualifierData, UInt32 inDataSize,
                            UInt32* outDataSize, void* outData) {
    if (inAddress == NULL || outDataSize == NULL) {
        return kAudioHardwareIllegalOperationError;
    }
    if (inObjectID == kObjectPlugIn) {
        return PlugInProperty(inAddress, inQualifierDataSize, inQualifierData, inDataSize, outDataSize, outData);
    }
    if (IsDevice(inObjectID)) {
        return DeviceProperty(inObjectID, inAddress, inDataSize, outDataSize, outData);
    }
    if (IsStream(inObjectID)) {
        return StreamProperty(inObjectID, inAddress, inDataSize, outDataSize, outData);
    }
    if (IsControl(inObjectID)) {
        return ControlProperty(inObjectID, inAddress, inDataSize, outDataSize, outData);
    }
    return kAudioHardwareBadObjectError;
}

// MARK: - Свойства: интерфейс HAL

static Boolean ZvonkoHasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                 const AudioObjectPropertyAddress* inAddress) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) {
        return false;
    }
    UInt32 size = 0;
    // Квалификатор нужен только TranslateUIDToDevice; для проверки наличия хватает его размера.
    CFStringRef noUID = NULL;
    return GetProperty(inObjectID, inAddress, sizeof(CFStringRef), &noUID, 0, &size, NULL) == kAudioHardwareNoError;
}

static OSStatus ZvonkoIsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                         const AudioObjectPropertyAddress* inAddress, Boolean* outIsSettable) {
    if (inDriver != gDriverRef || outIsSettable == NULL) {
        return kAudioHardwareBadObjectError;
    }
    if (!ZvonkoHasProperty(inDriver, inObjectID, inClientProcessID, inAddress)) {
        return kAudioHardwareUnknownPropertyError;
    }
    switch (inAddress->mSelector) {
    case kAudioDevicePropertyNominalSampleRate:
        *outIsSettable = IsDevice(inObjectID);
        break;
    case kAudioStreamPropertyIsActive:
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat:
        *outIsSettable = IsStream(inObjectID);
        break;
    case kAudioLevelControlPropertyScalarValue:
    case kAudioLevelControlPropertyDecibelValue:
        *outIsSettable = inObjectID == kObjectMicVolume;
        break;
    case kAudioBooleanControlPropertyValue:
        *outIsSettable = inObjectID == kObjectMicMute;
        break;
    default:
        *outIsSettable = false;
        break;
    }
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoGetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                          const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                          const void* inQualifierData, UInt32* outDataSize) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef) {
        return kAudioHardwareBadObjectError;
    }
    return GetProperty(inObjectID, inAddress, inQualifierDataSize, inQualifierData, 0, outDataSize, NULL);
}

static OSStatus ZvonkoGetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                      const void* inQualifierData, UInt32 inDataSize, UInt32* outDataSize,
                                      void* outData) {
    (void)inClientProcessID;
    if (inDriver != gDriverRef || outData == NULL) {
        return kAudioHardwareBadObjectError;
    }
    return GetProperty(inObjectID, inAddress, inQualifierDataSize, inQualifierData, inDataSize, outDataSize, outData);
}

/// Формат один: 48 кГц, стерео Float32. Принимаем только его.
static Boolean IsOurFormat(const AudioStreamBasicDescription* format) {
    AudioStreamBasicDescription ours = StreamFormat();
    return format->mSampleRate == ours.mSampleRate && format->mFormatID == ours.mFormatID
        && format->mChannelsPerFrame == ours.mChannelsPerFrame && format->mBitsPerChannel == ours.mBitsPerChannel
        && (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
}

static OSStatus ZvonkoSetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID,
                                      const AudioObjectPropertyAddress* inAddress, UInt32 inQualifierDataSize,
                                      const void* inQualifierData, UInt32 inDataSize, const void* inData) {
    (void)inClientProcessID;
    (void)inQualifierDataSize; (void)inQualifierData;
    if (inDriver != gDriverRef || inAddress == NULL || inData == NULL) {
        return kAudioHardwareBadObjectError;
    }
    if (IsDevice(inObjectID) && inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inDataSize < sizeof(Float64)) {
            return kAudioHardwareBadPropertySizeError;
        }
        return *(const Float64*)inData == kSampleRate ? kAudioHardwareNoError : kAudioHardwareIllegalOperationError;
    }
    if (IsStream(inObjectID)) {
        switch (inAddress->mSelector) {
        case kAudioStreamPropertyIsActive:
            if (inDataSize < sizeof(UInt32)) {
                return kAudioHardwareBadPropertySizeError;
            }
            os_unfair_lock_lock(&gStateLock);
            gStreamActive[inObjectID == kObjectMicStream ? 0 : 1] = *(const UInt32*)inData != 0;
            os_unfair_lock_unlock(&gStateLock);
            return kAudioHardwareNoError;
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            if (inDataSize < sizeof(AudioStreamBasicDescription)) {
                return kAudioHardwareBadPropertySizeError;
            }
            return IsOurFormat((const AudioStreamBasicDescription*)inData) ? kAudioHardwareNoError
                                                                           : kAudioDeviceUnsupportedFormatError;
        default:
            break;
        }
    }
    if (inObjectID == kObjectMicVolume && (inAddress->mSelector == kAudioLevelControlPropertyScalarValue
                                           || inAddress->mSelector == kAudioLevelControlPropertyDecibelValue)) {
        if (inDataSize < sizeof(Float32)) {
            return kAudioHardwareBadPropertySizeError;
        }
        Float32 value = *(const Float32*)inData;
        Float32 scalar = inAddress->mSelector == kAudioLevelControlPropertyScalarValue ? ClampScalar(value)
                                                                                       : DecibelsToScalar(value);
        atomic_store(&gVolumeScalar, scalar);
        AudioObjectPropertyAddress changed[2] = {
            { kAudioLevelControlPropertyScalarValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
            { kAudioLevelControlPropertyDecibelValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain },
        };
        if (gHost != NULL) {
            gHost->PropertiesChanged(gHost, kObjectMicVolume, 2, changed);
        }
        return kAudioHardwareNoError;
    }
    if (inObjectID == kObjectMicMute && inAddress->mSelector == kAudioBooleanControlPropertyValue) {
        if (inDataSize < sizeof(UInt32)) {
            return kAudioHardwareBadPropertySizeError;
        }
        atomic_store(&gMute, *(const UInt32*)inData != 0 ? 1u : 0u);
        AudioObjectPropertyAddress changed = {
            kAudioBooleanControlPropertyValue, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
        };
        if (gHost != NULL) {
            gHost->PropertiesChanged(gHost, kObjectMicMute, 1, &changed);
        }
        return kAudioHardwareNoError;
    }
    return kAudioHardwareUnknownPropertyError;
}

// MARK: - IO

static OSStatus ZvonkoStartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || !IsDevice(inDeviceObjectID)) {
        return kAudioHardwareBadObjectError;
    }
    os_unfair_lock_lock(&gStateLock);
    if (gIOCount[0] + gIOCount[1] == 0) {
        // Часы запускаются заново: старый звук в кольце к новым временам не относится.
        atomic_store(&gAnchorHostTime, mach_absolute_time());
        os_unfair_lock_lock(&gRingLock);
        gWriteEnd = -1;
        os_unfair_lock_unlock(&gRingLock);
    }
    gIOCount[DeviceIndex(inDeviceObjectID)] += 1;
    os_unfair_lock_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoStopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    (void)inClientID;
    if (inDriver != gDriverRef || !IsDevice(inDeviceObjectID)) {
        return kAudioHardwareBadObjectError;
    }
    os_unfair_lock_lock(&gStateLock);
    int index = DeviceIndex(inDeviceObjectID);
    if (gIOCount[index] > 0) {
        gIOCount[index] -= 1;
    }
    os_unfair_lock_unlock(&gStateLock);
    return kAudioHardwareNoError;
}

/// Общие часы: оба устройства считают время от одного момента, поэтому время сэмпла у них совпадает.
static OSStatus ZvonkoGetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                       UInt32 inClientID, Float64* outSampleTime, UInt64* outHostTime,
                                       UInt64* outSeed) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID;
    const UInt64 anchor = atomic_load(&gAnchorHostTime);
    const Float64 ticksPerPeriod = gHostTicksPerFrame * kZeroTimeStampPeriod;
    const UInt64 now = mach_absolute_time();
    const UInt64 periods = now > anchor ? (UInt64)((Float64)(now - anchor) / ticksPerPeriod) : 0;
    *outSampleTime = (Float64)(periods * kZeroTimeStampPeriod);
    *outHostTime = anchor + (UInt64)((Float64)periods * ticksPerPeriod);
    *outSeed = 1;
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoWillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                        UInt32 inClientID, UInt32 inOperationID, Boolean* outWillDo,
                                        Boolean* outWillDoInPlace) {
    (void)inDriver; (void)inClientID;
    Boolean willDo = false;
    if (inDeviceObjectID == kObjectMic) {
        willDo = inOperationID == kAudioServerPlugInIOOperationReadInput;
    } else if (inDeviceObjectID == kObjectFeed) {
        willDo = inOperationID == kAudioServerPlugInIOOperationWriteMix;
    }
    if (outWillDo != NULL) {
        *outWillDo = willDo;
    }
    if (outWillDoInPlace != NULL) {
        *outWillDoInPlace = true;
    }
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoBeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                       UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                       const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    (void)inDriver; (void)inDeviceObjectID; (void)inClientID; (void)inOperationID; (void)inIOBufferFrameSize;
    (void)inIOCycleInfo;
    return kAudioHardwareNoError;
}

static OSStatus ZvonkoEndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                     UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize,
                                     const AudioServerPlugInIOCycleInfo* inIOCycleInfo) {
    return ZvonkoBeginIOOperation(inDriver, inDeviceObjectID, inClientID, inOperationID, inIOBufferFrameSize,
                                  inIOCycleInfo);
}

/// Копия `frames` кадров между кольцом (с кадра `ringIndex`, с переходом через край) и линейным буфером.
static void RingCopy(UInt64 ringIndex, Float32* linear, UInt32 frames, Boolean toRing) {
    UInt32 start = (UInt32)(ringIndex & (kRingFrames - 1));
    UInt32 first = kRingFrames - start < frames ? kRingFrames - start : frames;
    Float32* ringStart = gRing + (size_t)start * kChannels;
    if (toRing) {
        memcpy(ringStart, linear, first * kBytesPerFrame);
        memcpy(gRing, linear + (size_t)first * kChannels, (frames - first) * kBytesPerFrame);
    } else {
        memcpy(linear, ringStart, first * kBytesPerFrame);
        memcpy(linear + (size_t)first * kChannels, gRing, (frames - first) * kBytesPerFrame);
    }
}

static void RingClear(UInt64 ringIndex, UInt32 frames) {
    UInt32 start = (UInt32)(ringIndex & (kRingFrames - 1));
    UInt32 first = kRingFrames - start < frames ? kRingFrames - start : frames;
    memset(gRing + (size_t)start * kChannels, 0, first * kBytesPerFrame);
    memset(gRing, 0, (frames - first) * kBytesPerFrame);
}

/// Feed: приложение пишет кадры с времени `sampleTime`. Пропуск с прошлой записи заполняется тишиной,
/// чтобы микрофон не отдал старый звук из кольца.
static void FeedWrite(Float64 sampleTime, const Float32* buffer, UInt32 frames) {
    if (sampleTime < 0 || frames == 0) {
        return;
    }
    if (frames > kRingFrames) {
        buffer += (size_t)(frames - kRingFrames) * kChannels;
        sampleTime += frames - kRingFrames;
        frames = kRingFrames;
    }
    os_unfair_lock_lock(&gRingLock);
    if (gWriteEnd >= 0 && sampleTime > gWriteEnd) {
        Float64 gap = sampleTime - gWriteEnd;
        UInt32 clear = gap > kRingFrames ? kRingFrames : (UInt32)gap;
        RingClear((UInt64)(sampleTime - clear), clear);
    }
    RingCopy((UInt64)sampleTime, (Float32*)buffer, frames, true);
    Float64 end = sampleTime + frames;
    if (end > gWriteEnd) {
        gWriteEnd = end;
    }
    os_unfair_lock_unlock(&gRingLock);
}

/// Громкость и mute входа, которые выставил звонок (Zoom «Input volume») или Системные настройки.
static void ApplyInputVolume(Float32* buffer, UInt32 frames) {
    const Float32 scalar = atomic_load(&gVolumeScalar);
    const size_t count = (size_t)frames * kChannels;
    if (atomic_load(&gMute) || scalar <= 0) {
        memset(buffer, 0, count * sizeof(Float32));
        return;
    }
    if (scalar >= 1) {
        return;
    }
    const Float32 gain = scalar * scalar;
    for (size_t index = 0; index < count; index++) {
        buffer[index] *= gain;
    }
}

/// Микрофон: кадры с времени `sampleTime`. Чего приложение не записало (ещё не дошло или слишком старое) —
/// тишина.
static void MicRead(Float64 sampleTime, Float32* buffer, UInt32 frames) {
    memset(buffer, 0, (size_t)frames * kBytesPerFrame);
    if (sampleTime < 0 || frames == 0) {
        return;
    }
    os_unfair_lock_lock(&gRingLock);
    Float64 writeEnd = gWriteEnd;
    if (writeEnd > 0) {
        Float64 validStart = writeEnd - kRingFrames > 0 ? writeEnd - kRingFrames : 0;
        Float64 from = sampleTime > validStart ? sampleTime : validStart;
        Float64 to = sampleTime + frames < writeEnd ? sampleTime + frames : writeEnd;
        if (to > from) {
            UInt32 offset = (UInt32)(from - sampleTime);
            RingCopy((UInt64)from, buffer + (size_t)offset * kChannels, (UInt32)(to - from), false);
        }
    }
    os_unfair_lock_unlock(&gRingLock);
    ApplyInputVolume(buffer, frames);
}

static OSStatus ZvonkoDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID,
                                    AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID,
                                    UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo* inIOCycleInfo,
                                    void* ioMainBuffer, void* ioSecondaryBuffer) {
    (void)inDriver; (void)inStreamObjectID; (void)inClientID; (void)ioSecondaryBuffer;
    if (ioMainBuffer == NULL || inIOCycleInfo == NULL) {
        return kAudioHardwareNoError;
    }
    if (inDeviceObjectID == kObjectMic && inOperationID == kAudioServerPlugInIOOperationReadInput) {
        MicRead(inIOCycleInfo->mInputTime.mSampleTime, (Float32*)ioMainBuffer, inIOBufferFrameSize);
    } else if (inDeviceObjectID == kObjectFeed && inOperationID == kAudioServerPlugInIOOperationWriteMix) {
        FeedWrite(inIOCycleInfo->mOutputTime.mSampleTime, (const Float32*)ioMainBuffer, inIOBufferFrameSize);
    }
    return kAudioHardwareNoError;
}
