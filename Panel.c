#include <CoreFoundation/CoreFoundation.h>
// macOS USB LCD transport. Protocol reference (CC BY 4.0, immortalbob):
// https://github.com/immortalbob/lian-li-universal-screen-protocol/blob/main/lianli-universal-screen-lcd.md
// Header and frame facts also published by https://github.com/sgtaziz/lian-li-linux
// No device reset, LED, configuration file, saved orientation or brightness changes.
#include "Panel.h"
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/usb/IOUSBLib.h>
#include <CommonCrypto/CommonCryptor.h>
#include <stdio.h>
#include <unistd.h>
#include <time.h>
#include <string.h>
#include <arpa/inet.h>
#include <mach/mach_error.h>
#include "Transparent.h"

enum { FRAME_LIMIT=512000, WIDTH=480, HEIGHT=1920 };
static IOUSBDeviceInterface300 **dev;
static IOUSBInterfaceInterface300 **iface;
static bool opened=false,claimed=false;
static UInt8 inpipe,outpipe;
static char message[256];
static uint8_t packet[512+FRAME_LIMIT],ack[512];

void panelClose(void) {
    if(iface) {
        if(claimed) (*iface)->USBInterfaceClose(iface);
        (*iface)->Release(iface);
        iface=NULL;
    }
    if(dev) {
        if(opened) (*dev)->USBDeviceClose(dev);
        (*dev)->Release(dev);
        dev=NULL;
    }
    opened=claimed=false;
    inpipe=outpipe=0;
}
static bool fail(const char *what) {
    snprintf(message,sizeof(message),"%s",what);
    return false;
}
static bool usbError(IOReturn r,const char *what) {
    snprintf(message,sizeof(message),"%s (%08x)",what,r);
    return false;
}
const char *panelError(void) {return message;}
#define TRY(what,expr) do {IOReturn _result=(expr);if(_result)return usbError(_result,what);}while(0)
static void *plugin(io_service_t svc,CFUUIDRef type,CFUUIDRef id) {
    IOCFPlugInInterface **p=NULL;
    SInt32 score=0;
    IOReturn rc=IOCreatePlugInInterfaceForService(svc,type,kIOCFPlugInInterfaceID,&p,&score);
    IOObjectRelease(svc);
    if(rc||!p){usbError(rc,"USB access unavailable");return NULL;}
    void *obj=NULL;
    HRESULT hr=(*p)->QueryInterface(p,CFUUIDGetUUIDBytes(id),(LPVOID *)&obj);
    (*p)->Release(p);
    if(hr||!obj){fail("USB interface unavailable");return NULL;}
    return obj;
}

static bool attach(void) {
    int v=0x1cbe,p=0xa088;
    CFMutableDictionaryRef match=IOServiceMatching("IOUSBHostDevice");
    if(!match)return fail("USB registry unavailable");
    CFNumberRef vend=CFNumberCreate(NULL,kCFNumberIntType,&v),prod=CFNumberCreate(NULL,kCFNumberIntType,&p);
    CFDictionarySetValue(match,CFSTR("idVendor"),vend);
    CFDictionarySetValue(match,CFSTR("idProduct"),prod);
    CFRelease(vend);CFRelease(prod);
    io_iterator_t it=0;
    TRY("USB discovery",IOServiceGetMatchingServices(kIOMainPortDefault,match,&it));
    io_service_t svc=IOIteratorNext(it),extra=IOIteratorNext(it);
    IOObjectRelease(it);
    if(!svc)return fail("Waiting for LIAN LI 8.8″");
    if(extra) {IOObjectRelease(svc);IOObjectRelease(extra);return fail("Multiple LIAN LI screens connected");}
    dev=plugin(svc,kIOUSBDeviceUserClientTypeID,kIOUSBDeviceInterfaceID300);
    if(!dev)return false;
    UInt16 vid=0,pid=0;
    TRY("USB vendor",(*dev)->GetDeviceVendor(dev,&vid));
    TRY("USB product",(*dev)->GetDeviceProduct(dev,&pid));
    if(vid!=v||pid!=p)return fail("Device mismatch");
    TRY("USB display busy",(*dev)->USBDeviceOpen(dev));opened=true;
    UInt8 cfg=0;
    TRY("USB configuration",(*dev)->GetConfiguration(dev,&cfg));
    IOUSBConfigurationDescriptorPtr desc=NULL;
    TRY("USB descriptor",(*dev)->GetConfigurationDescriptorPtr(dev,0,&desc));
    if(!desc || desc->bNumInterfaces!=1 || !desc->bConfigurationValue)return fail("Unexpected interface configuration");
    if(!cfg) TRY("USB configuration",(*dev)->SetConfiguration(dev,desc->bConfigurationValue));
    IOUSBFindInterfaceRequest req={kIOUSBFindInterfaceDontCare,kIOUSBFindInterfaceDontCare,kIOUSBFindInterfaceDontCare,kIOUSBFindInterfaceDontCare};
    for(int n=0;n<20;n++){
        TRY("USB interface discovery",(*dev)->CreateInterfaceIterator(dev,&req,&it));
        svc=IOIteratorNext(it);IOObjectRelease(it);
        if(svc)break;
        usleep(50000);
    }
    if(!svc)return fail("No USB interface published");
    iface=plugin(svc,kIOUSBInterfaceUserClientTypeID,kIOUSBInterfaceInterfaceID300);
    if(!iface)return false;
    TRY("Display in use",(*iface)->USBInterfaceOpen(iface));claimed=true;
    UInt8 n=0,i=0,cls=0;
    TRY("Interface number",(*iface)->GetInterfaceNumber(iface,&i));
    TRY("Interface class",(*iface)->GetInterfaceClass(iface,&cls));
    TRY("Interface endpoints",(*iface)->GetNumEndpoints(iface,&n));
    if(i!=0||n!=2||cls!=0xff)return fail("Unexpected USB interface");
    for(UInt8 k=1;k<=n;k++){
        UInt8 dir,ep,typ,interval;UInt16 maxpkt;
        TRY("Display pipes",(*iface)->GetPipeProperties(iface,k,&dir,&ep,&typ,&maxpkt,&interval));
        if(ep==1 && typ==kUSBBulk && maxpkt==512){
            if(dir==kUSBIn)inpipe=k;
            if(dir==kUSBOut)outpipe=k;
        }
    }
    if(!inpipe||!outpipe)return fail("Display endpoints unavailable");
    return true;
}

static bool sendCommand(uint8_t op,const void *data,size_t len) {
    if(len>FRAME_LIMIT || !((op==0x0a && !len)||(op==0x7b && !len)||(op==0x34 && !len)||
         (op==0x7a && !len)||((op==0x65||op==0x66)&&data&&len)))return fail("Unsupported frame");
    uint8_t plain[500]={op,0,0x1a,0x6d};
    static uint32_t prev=0;
    uint32_t stamp=(uint32_t)(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)/1000000);
    if((int32_t)(stamp-prev)<=0 && prev)stamp=prev+1;
    prev=stamp;
    uint32_t size=htonl((uint32_t)len);
    memcpy(plain+4,&stamp,4);memcpy(plain+8,&size,4);
    size_t moved=0;
    const char *key="slv3tuzx";
    if(CCCrypt(kCCEncrypt,kCCAlgorithmDES,kCCOptionPKCS7Padding,key,8,key,plain,sizeof(plain),
         packet,504,&moved)!=kCCSuccess || moved!=504)return fail("Frame encoding failed");
    packet[510]=0xa1;packet[511]=0x1a;
    if(len)memcpy(packet+512,data,len);
    TRY("Screen write",(*iface)->WritePipeTO(iface,outpipe,packet,(UInt32)(512+len),2000,3000));
    for(int i=0;i<6;i++){
        UInt32 got=sizeof(ack);
        TRY("Screen read",(*iface)->ReadPipeTO(iface,inpipe,ack,&got,2500,3500));
        // macOS delivers a separate empty termination packet between replies.
        if(got==512 && ack[0]==op && ack[1]==0xc8 && !memcmp(ack+2,&stamp,4))return true;
    }
    return fail("Unexpected LCD reply");
}

static bool initialize(void){
    if(!attach()||!sendCommand(0x0a,NULL,0))return false;
    if(memcmp(ack+8,"lianli88",8))return fail("Unsupported display firmware");
    if(!sendCommand(0x7b,NULL,0))return false;
    usleep(150000);
    if(!sendCommand(0x34,NULL,0))return false;
    usleep(300000);
    return sendCommand(0x66,transparent_png,sizeof transparent_png);
}

bool panelPresent(const uint8_t *data,size_t len) {
    if(!data||len<24||len>FRAME_LIMIT||data[0]!=0xff||data[1]!=0xd8||data[len-2]!=0xff||data[len-1]!=0xd9)
        return fail("Invalid JPEG frame");
    if(!claimed && !initialize()){panelClose();return false;}
    if(!sendCommand(0x65,data,len)){panelClose();return false;}
    if(ack[8]>3){
        for(int i=0;i<20 && ack[8]>2;i++){
            usleep(50000);
            if(!sendCommand(0x7a,NULL,0)){panelClose();return false;}
        }
        if(ack[8]>2){panelClose();return fail("Display busy");}
    }
    message[0]=0;
    return true;
}
