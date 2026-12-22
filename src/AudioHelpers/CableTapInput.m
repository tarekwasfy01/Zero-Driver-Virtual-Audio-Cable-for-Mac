#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <AudioToolbox/AudioToolbox.h>
#import <stdatomic.h>
#import <math.h>
#import <signal.h>
#import <unistd.h>
#import <errno.h>

// A per-cable, process-scoped audio source. Only this process is tapped.
// stdin contains little-endian 48 kHz mono signed PCM. EOF tears down the device.
#define CAP 65536
static float ring[CAP];
static _Atomic unsigned long head, tail, queuedFrames, renderedFrames;
static _Atomic float queuedPeak, renderedPeak;
static _Atomic unsigned long captureFrames;
static _Atomic float capturePeak;
static int primed; // Accessed only by the AudioQueue render callback.
static volatile sig_atomic_t stopping;
static void stopSignal(int sig) { (void)sig; stopping=1; }
static void render(void *ctx, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    (void)ctx;
    float *out=buffer->mAudioData;
    unsigned n=buffer->mAudioDataBytesCapacity/sizeof(float);
    unsigned long t=atomic_load_explicit(&tail,memory_order_relaxed);
    unsigned long h=atomic_load_explicit(&head,memory_order_acquire);
    // Buffer a small amount before starting or resuming after an underrun.
    if(!primed && h-t>=2400) primed=1;
    for(unsigned i=0;i<n;i++) {
        if(primed && t<h) {
            out[i]=ring[(t++)&(CAP-1)];
            float peak=fabsf(out[i]), old=atomic_load_explicit(&renderedPeak,memory_order_relaxed);
            while(peak>old&&!atomic_compare_exchange_weak(&renderedPeak,&old,peak)){}
            atomic_fetch_add_explicit(&renderedFrames,1,memory_order_relaxed);
        }
        else { out[i]=0; if(primed) primed=0; }
    }
    atomic_store_explicit(&tail,t,memory_order_release);
    buffer->mAudioDataByteSize=n*sizeof(float);
    AudioQueueEnqueueBuffer(queue,buffer,0,NULL);
}
static OSStatus keepCaptureActive(AudioObjectID device,const AudioTimeStamp *now,
        const AudioBufferList *input,const AudioTimeStamp *inputTime,
        AudioBufferList *output,const AudioTimeStamp *outputTime,void *context) {
    (void)device; (void)now; (void)inputTime; (void)output; (void)outputTime; (void)context;
    if(input && input->mNumberBuffers) {
        UInt64 frames=0;
        for(UInt32 i=0;i<input->mNumberBuffers;i++) {
            const AudioBuffer *buffer=&input->mBuffers[i];
            if(buffer->mData && buffer->mNumberChannels) {
                frames=MAX(frames,buffer->mDataByteSize/(sizeof(float)*buffer->mNumberChannels));
                const float *samples=buffer->mData;
                size_t sampleCount=buffer->mDataByteSize/sizeof(float);
                for(size_t j=0;j<sampleCount;j++) {
                    float peak=fabsf(samples[j]),old=atomic_load_explicit(&capturePeak,memory_order_relaxed);
                    while(peak>old&&!atomic_compare_exchange_weak(&capturePeak,&old,peak)){}
                }
            }
        }
        atomic_fetch_add_explicit(&captureFrames,frames,memory_order_relaxed);
    }
    return noErr;
}
static int check(OSStatus s,const char *op) {
    if(s) fprintf(stderr,"CableTapInput %s failed: %d\n",op,(int)s);
    return s==noErr;
}
static NSArray<NSString*> *physicalOutputUIDs(void) {
    AudioObjectPropertyAddress a={kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size=0; if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&size)) return NULL;
    AudioObjectID *ids=calloc(1,size); NSMutableArray<NSDictionary*> *ranked=[NSMutableArray array];
    AudioObjectID defaultOutput=0; UInt32 defaultSize=sizeof(defaultOutput);
    a.mSelector=kAudioHardwarePropertyDefaultOutputDevice;
    (void)AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&defaultSize,&defaultOutput);
    a.mSelector=kAudioHardwarePropertyDevices;
    if(!AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&size,ids)) {
        for(unsigned i=0;i<size/sizeof(*ids);i++) {
            UInt32 transport=0,n=sizeof(transport); a.mSelector=kAudioDevicePropertyTransportType;
            if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&transport)) continue;
            CFStringRef uid=NULL; a.mSelector=kAudioDevicePropertyDeviceUID; n=sizeof(uid);
            if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&uid) || !uid) continue;
            NSString *text=(__bridge NSString*)uid;
            a.mSelector=kAudioObjectPropertyName; CFStringRef deviceName=NULL; n=sizeof(deviceName);
            if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&deviceName) || !deviceName)continue;
            NSString *name=(__bridge NSString*)deviceName;
            if([text containsString:@"virtualcables"] || [text containsString:@"speakerprobe"] ||
               [name localizedCaseInsensitiveContainsString:@"virtual"] || [name localizedCaseInsensitiveContainsString:@"loopback"] ||
               [name localizedCaseInsensitiveContainsString:@"MacUSBIP"]) continue;
            a.mSelector=kAudioDevicePropertyStreamConfiguration; a.mScope=kAudioDevicePropertyScopeOutput; n=0;
            if(AudioObjectGetPropertyDataSize(ids[i],&a,0,NULL,&n) || n<sizeof(AudioBufferList)) continue;
            AudioBufferList *streams=calloc(1,n); if(!streams) continue;
            int hasOutput=0; if(!AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,streams))
                for(UInt32 j=0;j<streams->mNumberBuffers;j++)if(streams->mBuffers[j].mNumberChannels){hasOutput=1;break;}
            free(streams); if(!hasOutput)continue;
            int score=0;
            if(transport==kAudioDeviceTransportTypeBuiltIn)score=100;
            else if([name localizedCaseInsensitiveContainsString:@"built-in"] ||
                    [name localizedCaseInsensitiveContainsString:@"internal"] ||
                    [name localizedCaseInsensitiveContainsString:@"speaker"] ||
                    [name localizedCaseInsensitiveContainsString:@"realtek"] ||
                    [name localizedCaseInsensitiveContainsString:@"alc"] ||
                    [name localizedCaseInsensitiveContainsString:@"analog"])score=80;
            else if(ids[i]==defaultOutput)score=50;
            else score=10;
            [ranked addObject:@{@"score":@(score),@"uid":(__bridge NSString*)uid}];
        }
    }
    free(ids);
    [ranked sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y) {
        return [y[@"score"] compare:x[@"score"]];
    }];
    NSMutableArray<NSString*> *uids=[NSMutableArray array];
    for(NSDictionary *entry in ranked) if(![uids containsObject:entry[@"uid"]]) [uids addObject:entry[@"uid"]];
    return uids;
}
static NSArray<NSString*> *physicalInputUIDs(void) {
    AudioObjectPropertyAddress a={kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
    UInt32 size=0; if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&size)) return @[];
    AudioObjectID *ids=calloc(1,size); NSMutableArray<NSDictionary*> *ranked=[NSMutableArray array];
    AudioObjectID defaultInput=0; UInt32 defaultSize=sizeof(defaultInput);
    a.mSelector=kAudioHardwarePropertyDefaultInputDevice;
    (void)AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&defaultSize,&defaultInput);
    a.mSelector=kAudioHardwarePropertyDevices;
    if(ids && !AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&size,ids)) {
        for(unsigned i=0;i<size/sizeof(*ids);i++) {
            UInt32 transport=0,n=sizeof(transport); a.mSelector=kAudioDevicePropertyTransportType;
            if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&transport) || transport==kAudioDeviceTransportTypeBluetooth) continue;
            CFStringRef uid=NULL; a.mSelector=kAudioDevicePropertyDeviceUID; n=sizeof(uid);
            if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&uid) || !uid) continue;
            NSString *text=(__bridge NSString*)uid;
            a.mSelector=kAudioObjectPropertyName; CFStringRef deviceName=NULL; n=sizeof(deviceName);
            if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&deviceName) || !deviceName) continue;
            NSString *name=(__bridge NSString*)deviceName;
            if([text localizedCaseInsensitiveContainsString:@"virtualcables"] ||
               [name localizedCaseInsensitiveContainsString:@"virtual"] ||
               [name localizedCaseInsensitiveContainsString:@"loopback"] ||
               [name localizedCaseInsensitiveContainsString:@"MacUSBIP"] ||
               [name localizedCaseInsensitiveContainsString:@"Bluetooth"]) continue;
            a.mSelector=kAudioDevicePropertyStreamConfiguration; a.mScope=kAudioDevicePropertyScopeInput; n=0;
            if(AudioObjectGetPropertyDataSize(ids[i],&a,0,NULL,&n) || n<sizeof(AudioBufferList)) continue;
            AudioBufferList *streams=calloc(1,n); if(!streams) continue;
            int hasInput=0; if(!AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,streams))
                for(UInt32 j=0;j<streams->mNumberBuffers;j++) if(streams->mBuffers[j].mNumberChannels){hasInput=1;break;}
            free(streams); if(!hasInput) continue;
            int score=10;
            if(transport==kAudioDeviceTransportTypeBuiltIn) score=100;
            else if([name localizedCaseInsensitiveContainsString:@"built-in"] ||
                    [name localizedCaseInsensitiveContainsString:@"internal"] ||
                    [name localizedCaseInsensitiveContainsString:@"microphone"] ||
                    [name localizedCaseInsensitiveContainsString:@"mic"] ||
                    [name localizedCaseInsensitiveContainsString:@"realtek"] ||
                    [name localizedCaseInsensitiveContainsString:@"analog"]) score=80;
            else if(ids[i]==defaultInput) score=50;
            [ranked addObject:@{@"score":@(score),@"uid":text}];
        }
    }
    free(ids);
    [ranked sortUsingComparator:^NSComparisonResult(NSDictionary *x,NSDictionary *y) { return [y[@"score"] compare:x[@"score"]]; }];
    NSMutableArray<NSString*> *uids=[NSMutableArray array];
    for(NSDictionary *entry in ranked) if(![uids containsObject:entry[@"uid"]]) [uids addObject:entry[@"uid"]];
    return uids;
}
int main(int argc,char **argv) { @autoreleasepool {
    if(argc!=2 && argc!=3) { fprintf(stderr,"usage: CableTapInput CABLE_NUMBER [PROBE_UUID]\n"); return 2; }
    NSString *probeName=nil;
    if(argc==3) {
        NSUUID *uuid=[[NSUUID alloc] initWithUUIDString:[NSString stringWithUTF8String:argv[2]]];
        if(!uuid) return 2;
        probeName=[@"Zero-Driver Virtual Audio Cable Probe " stringByAppendingString:uuid.UUIDString];
    }
    int number=atoi(argv[1]); if(number<1 || number>32) return 2;
    struct sigaction sa={0}; sa.sa_handler=stopSignal; sigemptyset(&sa.sa_mask);
    sigaction(SIGTERM,&sa,NULL); sigaction(SIGINT,&sa,NULL); signal(SIGPIPE,SIG_IGN);
    AudioQueueRef queue=NULL; AudioObjectID tap=0, device=0, process=0;
    AudioDeviceIOProcID captureIO=NULL; BOOL captureStarted=NO;
    CATapDescription *desc=nil; NSDictionary *configuration=nil;
    NSArray<NSString*> *outputUIDs=nil;
    NSArray<NSString*> *inputUIDs=nil;
    NSString *underlayUID=nil;
    NSMutableArray *underlayCandidates=nil;
    CFStringRef uid=NULL;
    int result=1;
    AudioStreamBasicDescription fmt={.mSampleRate=48000,.mFormatID=kAudioFormatLinearPCM,
        .mFormatFlags=kAudioFormatFlagIsFloat|kAudioFormatFlagIsPacked,.mBytesPerPacket=4,
        .mFramesPerPacket=1,.mBytesPerFrame=4,.mChannelsPerFrame=1,.mBitsPerChannel=32};
#define TRY(expr) do { if(!check((expr),#expr)) goto cleanup; } while(0)
    TRY(AudioQueueNewOutput(&fmt,render,NULL,NULL,NULL,0,&queue));
    outputUIDs=physicalOutputUIDs();
    inputUIDs=physicalInputUIDs();
    if(outputUIDs.count) {
        CFStringRef deviceUID=(__bridge CFStringRef)outputUIDs.firstObject;
        TRY(AudioQueueSetProperty(queue,kAudioQueueProperty_CurrentDevice,&deviceUID,sizeof(deviceUID)));
    }
    for(int i=0;i<3;i++){ AudioQueueBufferRef b=NULL; TRY(AudioQueueAllocateBuffer(queue,2048,&b)); render(NULL,queue,b); }
    TRY(AudioQueueStart(queue,NULL));
    {
        AudioObjectPropertyAddress a={kAudioHardwarePropertyTranslatePIDToProcessObject,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        pid_t pid=getpid(); UInt32 size=sizeof(process);
        for(int i=0;i<30 && !process;i++) {
            TRY(AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,sizeof(pid),&pid,&size,&process));
            if(!process) usleep(100000);
        }
        if(!process) { fprintf(stderr,"process object unavailable\n"); goto cleanup; }
    }
    desc=[[CATapDescription alloc] initStereoMixdownOfProcesses:@[@(process)]];
    desc.name=[NSString stringWithFormat:@"Cable %d audio source",number];
    // This aggregate is strictly the recording side of the cable. The playback
    // aggregate routes audio to the physical output separately. Including that
    // physical output here turns the microphone endpoint into a duplex device,
    // which makes macOS list "Cable N Output" under Sound > Output as well.
    desc.privateTap=NO; desc.muteBehavior=CATapUnmuted;
    TRY(AudioHardwareCreateProcessTap(desc,&tap));
    {
        // Include the tap in the aggregate's creation composition. Creating an
        // empty aggregate and adding its tap afterwards can leave some HAL
        // clients (notably the Sound input picker) with the original, empty
        // direction cached even though later stream queries report channels.
        AudioObjectPropertyAddress a={kAudioTapPropertyUID,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        UInt32 size=sizeof(uid);
        TRY(AudioObjectGetPropertyData(tap,&a,0,NULL,&size,&uid));
        if(!uid) { fprintf(stderr,"process tap returned no UID\n"); goto cleanup; }
    }
    // Prefer a built-in microphone, then the default and other physical inputs.
    // Retry physical output clocks and finally tap-only if a candidate fails.
    underlayCandidates=[inputUIDs mutableCopy] ?: [NSMutableArray array];
    [underlayCandidates addObjectsFromArray:outputUIDs ?: @[]];
    [underlayCandidates addObject:[NSNull null]];
    for(id candidate in underlayCandidates) {
        BOOL withUnderlay=(candidate!=[NSNull null]);
        underlayUID=withUnderlay ? candidate : nil;
        NSMutableDictionary *draft=[@{@kAudioAggregateDeviceNameKey:probeName ?: [NSString stringWithFormat:@"Cable %d Output",number],
            @kAudioAggregateDeviceUIDKey:[@"com.tarekwasfy.zerodrivervirtualaudiocable.tap." stringByAppendingString:NSUUID.UUID.UUIDString],
            @kAudioAggregateDeviceIsPrivateKey:@0,
            @kAudioAggregateDeviceIsStackedKey:@0,
            @kAudioAggregateDeviceTapAutoStartKey:@1} mutableCopy];
        if(withUnderlay) {
            draft[@kAudioAggregateDeviceMainSubDeviceKey]=underlayUID;
            draft[@kAudioAggregateDeviceSubDeviceListKey]=@[@{@kAudioSubDeviceUIDKey:underlayUID}];
        }
        configuration=draft;
        OSStatus createStatus=AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)configuration,&device);
        if(createStatus!=noErr) {
            fprintf(stderr,"aggregate create failed underlay=%s status=%d; trying next fallback\n",underlayUID.UTF8String ?: "tap-only",(int)createStatus);
            device=0; continue;
        }
        AudioObjectPropertyAddress tapAddress={kAudioAggregateDevicePropertyTapList,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        CFArrayRef tapList=(__bridge CFArrayRef)@[((__bridge NSString*)uid)];
        OSStatus tapStatus=AudioObjectSetPropertyData(device,&tapAddress,0,NULL,sizeof(tapList),&tapList);
        UInt32 inputChannels=0;
        if(tapStatus==noErr) {
            AudioObjectPropertyAddress streamAddress={kAudioDevicePropertyStreamConfiguration,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
            UInt32 streamSize=0;
            if(!AudioObjectGetPropertyDataSize(device,&streamAddress,0,NULL,&streamSize) && streamSize>=sizeof(AudioBufferList)) {
                AudioBufferList *streamList=calloc(1,streamSize);
                if(streamList) {
                    UInt32 actualSize=streamSize;
                    if(!AudioObjectGetPropertyData(device,&streamAddress,0,NULL,&actualSize,streamList))
                        for(UInt32 j=0;j<streamList->mNumberBuffers;j++) inputChannels+=streamList->mBuffers[j].mNumberChannels;
                    free(streamList);
                }
            }
            if(inputChannels) break;
        }
        fprintf(stderr,"aggregate tap/input validation failed underlay=%s status=%d channels=%u; trying next fallback\n",underlayUID.UTF8String ?: "tap-only",(int)tapStatus,inputChannels);
        AudioHardwareDestroyAggregateDevice(device); device=0;
        continue;
    }
    if(!device) { fprintf(stderr,"all aggregate underlay fallbacks failed\n"); goto cleanup; }
    {
        AudioObjectPropertyAddress a={kAudioDevicePropertyDeviceIsAlive,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
        UInt32 alive=0,size=sizeof(alive);
        for(int i=0;i<30 && !alive;i++) {
            TRY(AudioObjectGetPropertyData(device,&a,0,NULL,&size,&alive));
            if(!alive) usleep(100000);
        }
        if(!alive) { fprintf(stderr,"tap aggregate did not become alive\n"); goto cleanup; }
    }
    {
        AudioObjectPropertyAddress a={kAudioDevicePropertyStreams,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
        UInt32 size=0;
        for(int i=0;i<30;i++){ TRY(AudioObjectGetPropertyDataSize(device,&a,0,NULL,&size)); if(size) break; usleep(100000); }
        if(!size) { fprintf(stderr,"aggregate has no input streams\n"); goto cleanup; }
        a.mSelector=kAudioDevicePropertyStreamConfiguration; size=0;
        TRY(AudioObjectGetPropertyDataSize(device,&a,0,NULL,&size));
        if(size<sizeof(AudioBufferList)) { fprintf(stderr,"aggregate has no input stream configuration\n"); goto cleanup; }
        AudioBufferList *streams=calloc(1,size); if(!streams)goto cleanup;
        UInt32 querySize=size; TRY(AudioObjectGetPropertyData(device,&a,0,NULL,&querySize,streams));
        UInt32 channels=0; for(UInt32 i=0;i<streams->mNumberBuffers;i++)channels+=streams->mBuffers[i].mNumberChannels;
        free(streams);
        if(!channels) { fprintf(stderr,"aggregate input has zero channels\n"); goto cleanup; }
        // CoreAudio places subdevice channels before tap channels. Tell clients
        // that request ordinary stereo input to use the trailing tap pair,
        // rather than the physical microphone channels that make this public
        // aggregate discoverable in Sound settings.
        if(channels>=2) {
            UInt32 preferred[2]={channels-1,channels};
            AudioObjectPropertyAddress preferredAddress={kAudioDevicePropertyPreferredChannelsForStereo,kAudioDevicePropertyScopeInput,kAudioObjectPropertyElementMain};
            Boolean settable=false;
            OSStatus settableStatus=AudioObjectIsPropertySettable(device,&preferredAddress,&settable);
            OSStatus preferredStatus=(settableStatus==noErr && settable) ?
                AudioObjectSetPropertyData(device,&preferredAddress,0,NULL,sizeof(preferred),preferred) : (settableStatus ?: kAudioHardwareUnsupportedOperationError);
            fprintf(stderr,"preferred stereo input channels=%u,%u settable=%d status=%d\\n",preferred[0],preferred[1],settable,(int)preferredStatus);
        }
        CFStringRef deviceUID=NULL; a.mSelector=kAudioDevicePropertyDeviceUID; a.mScope=kAudioObjectPropertyScopeGlobal; size=sizeof(deviceUID);
        TRY(AudioObjectGetPropertyData(device,&a,0,NULL,&size,&deviceUID));
        UInt32 outputChannels=0;
        a.mSelector=kAudioDevicePropertyStreamConfiguration; a.mScope=kAudioDevicePropertyScopeOutput; size=0;
        if(!AudioObjectGetPropertyDataSize(device,&a,0,NULL,&size) && size>=sizeof(AudioBufferList)) {
            AudioBufferList *outputStreams=calloc(1,size);
            if(outputStreams) {
                UInt32 outputSize=size;
                if(!AudioObjectGetPropertyData(device,&a,0,NULL,&outputSize,outputStreams))
                    for(UInt32 i=0;i<outputStreams->mNumberBuffers;i++) outputChannels+=outputStreams->mBuffers[i].mNumberChannels;
                free(outputStreams);
            }
        }
        fprintf(stderr,"CableTapInput published name=%s uid=%s tap_uid=%s input_channels=%u output_channels=%u underlay=%s\\n",
            (probeName ?: [NSString stringWithFormat:@"Cable %d Output",number]).UTF8String,
            ((__bridge NSString*)deviceUID).UTF8String,((__bridge NSString*)uid).UTF8String,channels,outputChannels,
            underlayUID.UTF8String ?: "tap-only");
    }
    OSStatus captureStatus=AudioDeviceCreateIOProcID(device,keepCaptureActive,NULL,&captureIO);
    if(captureStatus!=noErr) {
        fprintf(stderr,"SystemAudioCaptureFailed: could not create the tap reader IOProc (status=%d)\n",(int)captureStatus);
        goto cleanup;
    }
    captureStatus=AudioDeviceStart(device,captureIO);
    if(captureStatus!=noErr) {
        fprintf(stderr,"SystemAudioCapturePermissionRequiredOrUnavailable: could not start the tap reader (status=%d). Allow this app under System Settings > Privacy & Security > Screen & System Audio Recording.\n",(int)captureStatus);
        goto cleanup;
    }
    captureStarted=YES;
    puts("READY"); fflush(stdout);
    {
        int16_t samples[1024]; unsigned char bytes[sizeof(samples)+1]; size_t carry=0;
        while(!stopping) {
            ssize_t n=read(STDIN_FILENO,bytes+carry,sizeof(bytes)-carry);
            if(n<0 && errno==EINTR) continue;
            if(n<=0) break;
            size_t total=carry+(size_t)n, count=total/2;
            memcpy(samples,bytes,count*2);
            unsigned long h=atomic_load_explicit(&head,memory_order_relaxed);
            unsigned long t=atomic_load_explicit(&tail,memory_order_acquire);
            for(size_t i=0;i<count && h-t<CAP;i++) {
                float sample=samples[i]/32768.0f;
                ring[(h++)&(CAP-1)]=sample;
                float peak=fabsf(sample), old=atomic_load_explicit(&queuedPeak,memory_order_relaxed);
                while(peak>old&&!atomic_compare_exchange_weak(&queuedPeak,&old,peak)){}
                atomic_fetch_add_explicit(&queuedFrames,1,memory_order_relaxed);
            }
            atomic_store_explicit(&head,h,memory_order_release);
            carry=total%2; if(carry) bytes[0]=bytes[total-1];
        }
    }
    result=0;
cleanup:
    fprintf(stderr,"CableTapInput queued_frames=%lu queued_peak=%.6f rendered_frames=%lu rendered_peak=%.6f\\n",
        atomic_load(&queuedFrames),atomic_load(&queuedPeak),atomic_load(&renderedFrames),atomic_load(&renderedPeak));
    fprintf(stderr,"CableTapInput captured_frames=%lu captured_peak=%.6f\\n",atomic_load(&captureFrames),atomic_load(&capturePeak));
    if(captureStarted) AudioDeviceStop(device,captureIO);
    if(captureIO) AudioDeviceDestroyIOProcID(device,captureIO);
    if(device) AudioHardwareDestroyAggregateDevice(device);
    if(tap) AudioHardwareDestroyProcessTap(tap);
    if(queue){ AudioQueueStop(queue,true); AudioQueueDispose(queue,true); }
    return result;
} }
