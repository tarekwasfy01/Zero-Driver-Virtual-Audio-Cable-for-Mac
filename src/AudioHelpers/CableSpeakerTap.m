#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <stdatomic.h>
#import <signal.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>

// A public playback endpoint, with a device-scoped tap feeding the router.
#define CAP 65536
static float ring[CAP];
static _Atomic unsigned long head,tail,receivedFrames; static _Atomic float receivedPeak;
static volatile sig_atomic_t stopping;
static double phase, ratio=1;
static void stopSignal(int sig){(void)sig; stopping=1;}
static OSStatus receive(AudioObjectID d,const AudioTimeStamp *now,const AudioBufferList *in,const AudioTimeStamp *it,AudioBufferList *out,const AudioTimeStamp *ot,void *ctx){
 (void)d;(void)now;(void)it;(void)out;(void)ot;(void)ctx;
 if(!in || !in->mNumberBuffers)return noErr;
 const AudioBuffer *b=&in->mBuffers[0];
 if(!b->mData || !b->mNumberChannels)return noErr;
 const float *p=b->mData; unsigned channels=b->mNumberChannels, frames=b->mDataByteSize/(4*channels);
 unsigned long h=atomic_load_explicit(&head,memory_order_relaxed), t=atomic_load_explicit(&tail,memory_order_acquire);
 for(unsigned i=0;i<frames;i++){
  float x=0;for(unsigned c=0;c<channels;c++)x+=p[i*channels+c]/channels;
  phase+=ratio;atomic_fetch_add(&receivedFrames,1);float ax=fabsf(x),old=atomic_load(&receivedPeak);while(ax>old&&!atomic_compare_exchange_weak(&receivedPeak,&old,ax)){}
  while(phase>=1){if(h-t<CAP)ring[(h++)&(CAP-1)]=x;phase-=1;}
 }
 atomic_store_explicit(&head,h,memory_order_release);return noErr;
}
static NSString *propertyString(AudioObjectID id,AudioObjectPropertySelector sel){
 AudioObjectPropertyAddress a={sel,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
 CFStringRef s=NULL;UInt32 n=sizeof(s);
 return AudioObjectGetPropertyData(id,&a,0,NULL,&n,&s) || !s ? nil : (__bridge NSString*)s;
}
static int hasOutput(AudioObjectID device){
 AudioObjectPropertyAddress a={kAudioDevicePropertyStreamConfiguration,kAudioDevicePropertyScopeOutput,kAudioObjectPropertyElementMain};
 UInt32 size=0;if(AudioObjectGetPropertyDataSize(device,&a,0,NULL,&size)||size<sizeof(AudioBufferList))return 0;
 AudioBufferList *list=calloc(1,size);if(!list)return 0;
 int found=0;if(!AudioObjectGetPropertyData(device,&a,0,NULL,&size,list))
  for(UInt32 i=0;i<list->mNumberBuffers;i++)if(list->mBuffers[i].mNumberChannels){found=1;break;}
 free(list);return found;
}
static void cleanupOldCableAggregates(void){
 AudioObjectPropertyAddress a={kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
 for(int pass=0;pass<40;pass++){
  UInt32 size=0;if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&size)||!size)break;
  AudioObjectID *ids=calloc(1,size), target=0;
  if(!AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&size,ids))
   for(unsigned i=0;i<size/sizeof(*ids);i++){
    NSString *uid=propertyString(ids[i],kAudioDevicePropertyDeviceUID);
    if([uid hasPrefix:@"com.tarekwasfy.zerodrivervirtualaudiocable.speaker."]){target=ids[i];break;}
   }
  free(ids);if(!target)break;
  OSStatus status=AudioHardwareDestroyAggregateDevice(target);
  if(status){fprintf(stderr,"CableSpeakerTap stale aggregate cleanup failed: %d\n",(int)status);break;}
 }
 a.mSelector=kAudioHardwarePropertyTapList;
 for(int pass=0;pass<40;pass++){
  UInt32 size=0;if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&size)||!size)break;
  AudioObjectID *ids=calloc(1,size),target=0;
  if(!AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&size,ids))
   for(unsigned i=0;i<size/sizeof(*ids);i++){
    NSString *name=propertyString(ids[i],kAudioObjectPropertyName);
    if([name hasPrefix:@"com.tarekwasfy.zerodrivervirtualaudiocable.speaker."]){target=ids[i];break;}
   }
  free(ids);if(!target)break;
  OSStatus status=AudioHardwareDestroyProcessTap(target);
  if(status){fprintf(stderr,"CableSpeakerTap stale tap cleanup failed: %d\n",(int)status);break;}
 }
}
static AudioObjectID hardwareOutput(void){
 AudioObjectPropertyAddress a={kAudioHardwarePropertyDevices,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
 UInt32 size=0;if(AudioObjectGetPropertyDataSize(kAudioObjectSystemObject,&a,0,NULL,&size))return 0;
 AudioObjectID *ids=calloc(1,size),result=0;int bestScore=-1;
 AudioObjectID defaultOutput=0;UInt32 defaultSize=sizeof(defaultOutput);a.mSelector=kAudioHardwarePropertyDefaultOutputDevice;
 (void)AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&defaultSize,&defaultOutput);a.mSelector=kAudioHardwarePropertyDevices;
 if(!AudioObjectGetPropertyData(kAudioObjectSystemObject,&a,0,NULL,&size,ids)){
  for(unsigned i=0;i<size/sizeof(*ids);i++){
   NSString *uid=propertyString(ids[i],kAudioDevicePropertyDeviceUID);
   NSString *name=propertyString(ids[i],kAudioObjectPropertyName);
   if(!uid || !name || [uid containsString:@"virtualcables"] || [uid containsString:@"speakerprobe"] ||
      [name localizedCaseInsensitiveContainsString:@"virtual"] || [name localizedCaseInsensitiveContainsString:@"loopback"] ||
      [name localizedCaseInsensitiveContainsString:@"MacUSBIP"] || !hasOutput(ids[i]))continue;
   UInt32 transport=0,n=sizeof(transport);a.mSelector=kAudioDevicePropertyTransportType;
   if(AudioObjectGetPropertyData(ids[i],&a,0,NULL,&n,&transport))transport=kAudioDeviceTransportTypeUnknown;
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
   if(score>bestScore){result=ids[i];bestScore=score;}
  }
 }
 free(ids);return result;
}

#define TRY(expr) do{OSStatus s=(expr);if(s){fprintf(stderr,"CableSpeakerTap %s: %d\n",#expr,(int)s);goto cleanup;}}while(0)
int main(int argc,char **argv){@autoreleasepool{
 if(argc==2 && !strcmp(argv[1],"--cleanup-all")){cleanupOldCableAggregates();return 0;}
 int number=argc==2?atoi(argv[1]):0;if(number<1 || number>32)return 2;
 signal(SIGTERM,stopSignal);signal(SIGINT,stopSignal);signal(SIGPIPE,SIG_IGN);
 AudioObjectID hardware=hardwareOutput(), speaker=0,tap=0,reader=0;
 AudioDeviceIOProcID io=NULL; CFStringRef tapUID=NULL; CFArrayRef list=NULL;
 NSString *hwUID=hardware ? propertyString(hardware,kAudioDevicePropertyDeviceUID) : nil;
 if(hardware) fprintf(stderr,"CableSpeakerTap physical output=%s\n",hwUID.UTF8String);
 else fprintf(stderr,"No physical output device; attempting tap-only aggregate playback endpoint\n");
 NSString *uid=[@"com.tarekwasfy.zerodrivervirtualaudiocable.speaker." stringByAppendingString:NSUUID.UUID.UUIDString];
 NSMutableDictionary *draft=[@{@kAudioAggregateDeviceNameKey:[NSString stringWithFormat:@"Cable %d Input",number],
  @kAudioAggregateDeviceUIDKey:uid,@kAudioAggregateDeviceIsPrivateKey:@0,
  @kAudioAggregateDeviceIsStackedKey:@0,@kAudioAggregateDeviceTapAutoStartKey:@1} mutableCopy];
 if(hardware) {
  draft[@kAudioAggregateDeviceSubDeviceListKey]=@[@{@kAudioSubDeviceUIDKey:hwUID}];
  draft[@kAudioAggregateDeviceMainSubDeviceKey]=hwUID;
 }
 NSDictionary *conf=draft;
 CATapDescription *desc=nil;NSDictionary *readerConf=nil;
 AudioObjectPropertyAddress a={kAudioTapPropertyUID,kAudioObjectPropertyScopeGlobal,kAudioObjectPropertyElementMain};
 UInt32 size=sizeof(tapUID);
 TRY(AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)conf,&speaker));
 if(!hardware) {
  BOOL output=false;
  for(int i=0;i<30 && !output;i++) { output=hasOutput(speaker); if(!output)usleep(100000); }
  fprintf(stderr,"CableSpeakerTap tap-only aggregate output=%s\n",output?"yes":"no");
  if(!output)goto cleanup;
 }
 desc=[[CATapDescription alloc] initExcludingProcesses:@[] andDeviceUID:uid withStream:0];
 desc.privateTap=NO;desc.muteBehavior=CATapUnmuted;desc.name=[uid stringByAppendingString:@".tap"];
 TRY(AudioHardwareCreateProcessTap(desc,&tap));
 readerConf=@{@kAudioAggregateDeviceNameKey:@"Zero-Driver Virtual Audio Cable private reader",
  @kAudioAggregateDeviceUIDKey:[uid stringByAppendingString:@".reader"],@kAudioAggregateDeviceIsPrivateKey:@1};
 TRY(AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)readerConf,&reader));
 TRY(AudioObjectGetPropertyData(tap,&a,0,NULL,&size,&tapUID));
 if(!tapUID)goto cleanup;
 list=(__bridge CFArrayRef)@[(__bridge NSString*)tapUID];a.mSelector=kAudioAggregateDevicePropertyTapList;
 TRY(AudioObjectSetPropertyData(reader,&a,0,NULL,sizeof(list),&list));
 {
  AudioStreamBasicDescription fmt={0};size=sizeof(fmt);a.mSelector=kAudioTapPropertyFormat;a.mScope=kAudioObjectPropertyScopeGlobal;
  TRY(AudioObjectGetPropertyData(tap,&a,0,NULL,&size,&fmt));
  if(fmt.mFormatID!=kAudioFormatLinearPCM || !(fmt.mFormatFlags&kAudioFormatFlagIsFloat) || fmt.mBitsPerChannel!=32 || fmt.mSampleRate<=0){fprintf(stderr,"Unsupported tap format\n");goto cleanup;}
  ratio=48000.0/fmt.mSampleRate;
  fprintf(stderr,"CableSpeakerTap format rate=%.1f channels=%u bits=%u flags=%08x\n",fmt.mSampleRate,fmt.mChannelsPerFrame,fmt.mBitsPerChannel,(unsigned)fmt.mFormatFlags);
 }
 TRY(AudioDeviceCreateIOProcID(reader,receive,NULL,&io));
 TRY(AudioDeviceStart(reader,io));
 puts("READY");fflush(stdout);
 while(!stopping){
  int16_t block[480]; unsigned long t=atomic_load_explicit(&tail,memory_order_relaxed), h=atomic_load_explicit(&head,memory_order_acquire);
  size_t n=MIN((unsigned long)480,h-t);
  if(!n){usleep(3000);continue;}
  for(size_t i=0;i<n;i++){float x=ring[(t++)&(CAP-1)];block[i]=(int16_t)(fmaxf(-1,fminf(0.999969f,x))*32768);}
  atomic_store_explicit(&tail,t,memory_order_release);
  size_t sent=0;while(sent<n*2 && !stopping){ssize_t w=write(STDOUT_FILENO,(char*)block+sent,n*2-sent);if(w<0 && errno==EINTR)continue;if(w<=0){stopping=1;break;}sent+=w;}
 }
cleanup:
 fprintf(stderr,"CableSpeakerTap frames=%lu peak=%.6f\n",atomic_load(&receivedFrames),atomic_load(&receivedPeak));
 if(io){AudioDeviceStop(reader,io);AudioDeviceDestroyIOProcID(reader,io);}
 if(reader){OSStatus s=AudioHardwareDestroyAggregateDevice(reader);fprintf(stderr,"CableSpeakerTap destroy reader=%d\n",(int)s);}
 if(tap){OSStatus s=AudioHardwareDestroyProcessTap(tap);fprintf(stderr,"CableSpeakerTap destroy tap=%d\n",(int)s);}
 if(speaker){OSStatus s=AudioHardwareDestroyAggregateDevice(speaker);fprintf(stderr,"CableSpeakerTap destroy speaker=%d\n",(int)s);}
 return stopping?0:1;
}}
