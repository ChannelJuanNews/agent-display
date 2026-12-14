#import "Board.h"
#import <CoreText/CoreText.h>
#import <Accelerate/Accelerate.h>
#import <ImageIO/ImageIO.h>
#import <math.h>

static const int W=1920,H=480,white=0xF5F8FF,muted=0x9DAFC8,mint=0x50EEB9,peach=0xFF986D,lilac=0xC2AAFF;
static int providerColor(Provider p){return p==ProviderCodex?0x66DEFF:p==ProviderAntigravity?lilac:peach;}
static CGContextRef ctx;
static void color(int rgb) {CGContextSetRGBFillColor(ctx,(rgb>>16)/255.,((rgb>>8)&255)/255.,(rgb&255)/255.,1);}
static void box(int x,int y,int w,int h,int rgb){color(rgb);CGContextFillRect(ctx,CGRectMake(x,y,w,h));}
static void dot(int x,int y,int r,int c){color(c);CGContextFillEllipseInRect(ctx,CGRectMake(x-r,y-r,2*r,2*r));}

static void text(NSString *t,int x,int base,int sz,int maxWidth,int rgb,NSString *font,int alignment) {
    if (!t.length || maxWidth<1) return;
    CTFontRef f=CTFontCreateWithName((__bridge CFStringRef)font,sz,NULL);
    NSDictionary *style=@{(__bridge NSString *)kCTFontAttributeName:(__bridge id)f,
          (__bridge NSString *)kCTForegroundColorFromContextAttributeName:@YES};
    NSAttributedString *a=[[NSAttributedString alloc] initWithString:t attributes:style];
    CTLineRef l=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)a);
    double len=CTLineGetTypographicBounds(l,NULL,NULL,NULL);
    if (len>maxWidth*1.25) {
        NSAttributedString *ell=[[NSAttributedString alloc] initWithString:@"…" attributes:style];
        CTLineRef el=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)ell);
        CTLineRef narrow=CTLineCreateTruncatedLine(l,maxWidth*1.22,kCTLineTruncationEnd,el);
        if (narrow) { CFRelease(l);l=narrow;len=CTLineGetTypographicBounds(l,NULL,NULL,NULL); }
        CFRelease(el);
    }
    double scale=MIN(1.0,maxWidth/MAX(len,1.));
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx,round(x-alignment*len*scale/2),base);
    CGContextScaleCTM(ctx,scale,-1);
    CGContextSetTextMatrix(ctx,CGAffineTransformIdentity);
    CGContextSetTextPosition(ctx,0,0);color(rgb);CTLineDraw(l,ctx);
    CGContextRestoreGState(ctx);
    CFRelease(l);CFRelease(f);
}
#define B @"HelveticaNeue-Bold"
#define M @"HelveticaNeue-Medium"
#define CODE @"Menlo-Bold"
static double measured(NSString *t,int size,NSString *font) {
    if (!t.length) return 0;
    CTFontRef face=CTFontCreateWithName((__bridge CFStringRef)font,size,NULL);
    NSAttributedString *a=[[NSAttributedString alloc] initWithString:t
        attributes:@{(__bridge NSString *)kCTFontAttributeName:(__bridge id)face}];
    CTLineRef line=CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)a);
    double length=CTLineGetTypographicBounds(line,NULL,NULL,NULL);
    CFRelease(line);CFRelease(face);return length;
}
static void title(NSString *t,int x,int base,int maxSize,int width,int alignment){
    double natural=measured(t,maxSize,B);
    int size=MAX((int)ceil(maxSize*.83),MIN(maxSize,(int)floor(maxSize*width/MAX(1.,natural))));
    text(t,x,base-(maxSize-size)/3,size,width,white,B,alignment);
}
static int statusColor(Phase p) {
    const int t[]={0xA9BBD0,0xAEC1D6,0xC0ACFF,0x58F2AD,0xFFD75B,0xFF746D,0xAAB7CE};return t[p];
}
// FNV-1a keeps the same character and timing when the list changes order.
static uint32_t identity(Session *s) {
    uint32_t h=2166136261u;
    const unsigned char *p=(const unsigned char *)s.key.UTF8String;
    if(p)while(*p){h^=*p++;h*=16777619u;}
    return h;
}
static void headgear(unsigned kind,int y,int color,double t) {
    const int navy=0x19223D,cream=0xFFEDB0;
    switch(kind){
        case 0: // Over-ear headphones
            box(10,y+5,64,7,navy);box(17,y-2,50,7,0xB898FF);
            box(10,y+3,9,21,0x9774ED);box(65,y+3,9,21,0x9774ED);
            box(4,y+17,14,23,0x7658CB);box(66,y+17,14,23,0x7658CB);
            box(4,y+17,9,17,0xC9ADFF);box(71,y+17,9,17,0xC9ADFF);
            box(69,y+39,5,6,0x9473E0);box(56,y+44,17,4,navy);box(53,y+42,8,6,0xB69CF6);
            break;
        case 1: // Knotted band
            box(10,y+12,64,7,color);box(5,y+13,9,9,cream);
            box(0,y+20,9,6,color);box(-5,y+24+(int)round(2*sin(t*5)),9,5,color);
            box(34,y+13,18,3,0xFEFAE6);
            break;
        case 2: // Radio antenna and status light
            box(40,y-6,5,13,0x7B93BD);box(37,y-9,11,9,0xFFC453);
            box(38,y-9,5,4,0xFFF0B7);box(35,y+4,15,5,0x3286AA);
            box(0,y+22,5,11,0xFBB941);box(79,y+22,5,11,0xFBB941);
            break;
        case 3: // Visor with a two-tone racing stripe
            box(17,y+2,52,6,0xF6784F);box(10,y+7,64,7,0xFFAC4E);
            box(25,y+2,5,12,0xFFF1D5);box(34,y+2,3,12,0xFFF1D5);
            box(50,y+11,32,5,0xFFDB84);box(3,y+18,6,12,0x3B89AB);
            break;
        case 4: // Baseball cap
            box(23,y-1,36,5,0x639AFC);box(14,y+4,54,8,0x5388F7);
            box(10,y+10,64,7,0x3564D0);box(2,y+14,38,5,0x96CCFF);
            box(34,y+1,5,10,0xC1E4FF);box(31,y+5,11,4,0xC1E4FF);
            break;
        default: // Knit cap with pom
            box(38,y-11,10,11,0xEF92BA);box(35,y-8,16,6,0xFFB6D5);
            box(24,y,36,5,0xDD598F);box(16,y+5,52,9,0xF779A8);
            for(int i=20;i<70;i+=9)box(i,y+5,3,8,0xCE497C);
            box(9,y+12,66,7,0xFFACCB);box(58,y+12,10,7,0xFFE1A2);
    }
}

static void monitor(Session *s,int offset) {
    int px=94,py=9;
    box(px,py,60,42,0x477E94);box(px+3,py+3,54,36,0x061825);
    box(px+3,py,54,2,0x6D9DB0);
    if([s.activity isEqual:@"Thinking"]){
        for(int i=0;i<3;i++) {
            int wave=round(7*fmax(0,sin(offset*0.34-i*1.4)));
            box(px+13+i*14,py+20-wave,7,7,wave>3?0xB4FFD8:mint);
        }
    } else if([s.activity isEqual:@"Running"] || [s.activity isEqual:@"Using tools"]) {
        for(int i=0;i<3;i++){
            box(px+9+i*4,py+10+i*4,5,5,mint);
            box(px+9+i*4,py+26-i*4,5,5,mint);
        }
        if(offset%15<10)box(px+26,py+26,17,5,mint);
    } else if([s.activity isEqual:@"Searching"] || [s.activity isEqual:@"Viewing"]){
        int dx=px+16+round(5*sin(offset*0.24));
        box(dx,py+8,19,19,0x93CCFF);box(dx+4,py+12,11,11,0x061825);
        box(dx+16,py+24,6,6,0x93CCFF);box(dx+21,py+29,6,6,0x93CCFF);
    } else {
        int n=offset%35;
        for(int i=0;i<3;i++){
            int w=MIN(8,MAX(0,n-i*9));
            if(w>0)box(px+8+(i==1?7:0),py+8+i*10,w*(i==1?4:5),4,i==1?0x7AB8FF:mint);
        }
    }
    box(px-13,53,76,5,0x6992A3);box(px+1,53,54,2,0x97C1D7);
}

static void bot(int x,int y,Session *s,int frame) {
    CGContextSaveGState(ctx);CGContextTranslateCTM(ctx,x,y);
    uint32_t id=identity(s);
    BOOL active=s.phase==Working,alert=s.phase==Waiting||s.phase==Failed;
    int c=alert?statusColor(s.phase):s.codex?0x56DCFF:s.antigravity?lilac:peach;
    int highlight=s.codex?0xC7F7FF:s.antigravity?0xF1E8FF:0xFFD2A4;
    int shade=s.codex?0x288EB8:s.antigravity?0x805DDA:0xD56043;
    if(alert)shade=s.phase==Waiting?0xD68B29:0xC3484B;
    int phase=(int)((id>>6)%397u)+frame;
    double t=phase/15.,pace=active?6.5+(id%9)*0.22:1.9+(id%7)*0.16;
    double bounce=(1-cos(t*pace))*0.5;
    int lift=round((active?5.5:1.8)*bounce);
    if(alert)lift=(int)round(9*pow(fmax(0,sin(t*4.7)),2));
    int blink=phase%(72+(int)(id%63))<3,look=(int)(t/2.9)%4;
    int dx=active?4:(look==1?-3:look==2?3:0);
    int z=-lift,eyes=0x091021;
    int step=active?round(3*sin(t*pace)):0;
    box(10+lift,61,64-2*lift,4,0x2B3C52);
    box(18+lift,61,48-2*lift,2,0x38516A);
    if(s.antigravity){
        // Hovering drone with two independent jets and a luminous visor.
        for(int i=0;i<2;i++){
            int jet=19+i*37;
            box(jet-3,z+42,15,7,shade);
            box(jet,z+49,9,4,highlight);
            box(jet+2,z+53,5,3+(int)round((active?4:2)*(1+sin(t*11+i))),c);
        }
        box(16,z+7,52,37,c);box(10,z+13,64,26,c);
        box(21,z+7,42,5,highlight);box(21,z+41,42,4,shade);
        box(15,z+17,54,17,eyes);box(20,z+14,44,23,eyes);
        for(int i=0;i<2;i++){
            int wing=i?74:0;
            box(wing,z+20,10,14,shade);box(wing+2,z+18,6,8,c);
            box(25+dx+i*26,z+23,8,blink?2:9,highlight);
            if(!blink)box(27+dx+i*26,z+20,4,3,highlight);
        }
        box(37,z+39,10,3,0x61EED9);
    }else if(s.codex){
        box(19,46+z,11,12+step,shade);box(54,46+z,11,12-step,shade);
        box(15,54+step+z,16,5,c);box(53,54-step+z,16,5,c);
        box(12,z+6,60,42,c);box(6,z+12,72,30,c);box(0,z+19,84,17,c);
        box(18,z+6,48,6,highlight);box(12,z+44,60,5,shade);
        box(12,z+18,60,18,eyes);box(17,z+16,50,22,eyes);
        box(24+dx,z+22,7,blink?2:12,highlight);box(53+dx,z+22,7,blink?2:12,highlight);
        box(35,z+41,14,2,highlight);
    }else{
        for(int i=0;i<4;i++){
            int xx=12+i*12+(i>1?18:0),yy=z+53+(i%2?step:-step);
            box(xx,z+44,6,yy-z-42,shade);box(xx,yy,6,6,c);
        }
        box(12,z+12,60,36,c);box(0,z+30,84,12,c);
        box(12,z+12,60,6,highlight);box(12,z+45,60,3,shade);
        box(24+dx,z+24,6,blink?2:11,eyes);box(54+dx,z+24,6,blink?2:11,eyes);
        box(19,z+36,8,3,0xF47758);box(58,z+36,8,3,0xF47758);
    }
    headgear(id%6,z,0x57DABC,t);
    if(s.phase==Shell){
        box(96,13,48,37,0x5B5078);box(99,16,42,31,0x1D1B34);
        text(@">",103,39,25,19,0xCAB8FF,CODE,0);
        if(phase%18<11)box(120,38,14,3,0xCAB8FF);
    }
    if(s.phase==Idle && !s.completedAt) {
        for(int i=0;i<2;i++){
            double a=fmod(t*0.32+0.5*i,1.);
            int pos=90+(int)(a*14+sin(6*a)*3.);
            CGContextSetAlpha(ctx,0.25+0.75*sin(M_PI*a));
            text(@"z",pos,round(51-48*a),round(13+10*a),22,0xBECDE4,CODE,0);
        }
        CGContextSetAlpha(ctx,1);
    }
    if(active) {
        monitor(s,phase);
        int tap=round(sin(t*(12.+(id%4)))*3.);
        box(71,38+z,7,10-z+tap,c);box(74,44+tap,12,6,highlight);box(87,44-tap,11,6,c);
    }
    if(alert)text(@"!",102,z+49,48,36,c,CODE,0);
    CGContextRestoreGState(ctx);
}
static void mark(Provider provider,int x,int y,int accent) {
    if(provider==ProviderAntigravity){
        for(int i=0;i<6;i++){
            box(x+17-i*3,y-18+i*6,9,8,accent);
            box(x+19+i*3,y-18+i*6,9,8,accent);
        }
        box(x+20,y+3,5,16,0x7EE5DF);box(x+15,y+8,15,5,0x7EE5DF);
    }else if(provider==ProviderCodex) {
        text(@">_",x,y+13,38,59,accent,CODE,0);
    } else {
        CGContextSaveGState(ctx);CGContextTranslateCTM(ctx,x+22,y);
        for(int i=0;i<12;i++){CGContextRotateCTM(ctx,M_PI/6);box(-3,-22,6,23,accent);}
        CGContextRestoreGState(ctx);
    }
}
static int mix(int a,int b,double v){
    int n=0;
    for (int i=0;i<=16;i+=8) n|=(int)round(((a>>i)&255)*(1-v)+((b>>i)&255)*v)<<i;
    return n;
}
static void sparkle(int x,int y,int size,int c) {
    int u=MAX(1,size/3);
    box(x-u,y-size,2*u,size*2,c);box(x-size,y-u,2*size,2*u,c);
}
static NSString *ageFor(Session *s,double now) {
    NSInteger elapsed=MAX(0,(NSInteger)(now-s.since));
    if ((s.phase==Working||s.phase==Waiting)&&s.since>0) {
        if(elapsed<3600)return [NSString stringWithFormat:@"%02ld:%02ld",elapsed/60,elapsed%60];
        if(elapsed<86400)return [NSString stringWithFormat:@"%ldh%02ldm",elapsed/3600,elapsed/60%60];
    }
    return elapsedTime(s.since,now);
}
static NSString *longAge(Session *s,double now) {
    if (s.since<=0 || s.since>now+5) return @"";
    NSInteger elapsed=MAX(0,(NSInteger)(now-s.since));
    if (elapsed<60)return [NSString stringWithFormat:@"%lds",elapsed];
    if (elapsed<3600)return [NSString stringWithFormat:@"%ldm %02lds",elapsed/60,elapsed%60];
    if (elapsed<86400)return [NSString stringWithFormat:@"%ldh %02ldm",elapsed/3600,elapsed/60%60];
    return [NSString stringWithFormat:@"%ldd %ldh",elapsed/86400,elapsed/3600%24];
}
static void symbol(Session *s,int x,int y,int radius,int ink,int bg,int frame) {
    CGContextSaveGState(ctx);
    CGContextTranslateCTM(ctx,x,y);
    CGContextScaleCTM(ctx,radius/16.,radius/16.);
    if (s.completedAt>0) {
        for(int i=0;i<3;i++)box(-15+i*4,-1+i*4,6,6,mint);
        for(int i=0;i<6;i++)box(-6+i*4,9-i*4,6,6,mint);
    } else switch(s.phase) {
        case Working:{
            dot(0,0,17,mix(bg,ink,0.14));
            for (int i=0;i<5;i++)box(-5+i*3,-9+i*2,3,18-i*4,ink);
            // A rotating arc signals ongoing work, never a percent complete.
            CGContextSetRGBStrokeColor(ctx,0.34,0.96,0.67,1);
            CGContextSetLineWidth(ctx,2.3);
            double start=fmod(frame*0.19,2*M_PI);
            CGContextAddArc(ctx,0,0,16,start,start+M_PI*1.35,0);
            CGContextStrokePath(ctx);break;
        }
        case Shell:
            for(int i=0;i<4;i++){
                box(-14+i*3,-12+i*3,5,5,ink);box(-14+i*3,8-i*3,5,5,ink);
            }
            box(2,8,14,4,ink);break;
        case Waiting:
            for(int i=0;i<8;i++)box(-2-i*2,-16+i*4,4+i*4,4,ink);
            box(-2,-6,4,11,bg);box(-2,8,4,4,bg);break;
        case Failed:
            dot(0,0,16,ink);
            for(int i=0;i<6;i++){box(-10+i*3,-10+i*3,5,5,bg);box(5-i*3,-10+i*3,5,5,bg);}
            break;
        case Idle:dot(-1,1,14,ink);dot(5,-5,12,bg);break;
        case Paused:box(-10,-12,7,24,ink);box(3,-12,7,24,ink);break;
        case Open:dot(0,0,13,ink);dot(0,0,9,bg);break;
    }
    CGContextRestoreGState(ctx);
}
static BOOL hideTools;
// Dollar totals run for the whole session. Tool counts reset each turn.
static void detailLine(Session *s,int left,int end,int base,int bg,BOOL big) {
    BOOL waiting=s.phase==Waiting;
    int width=end-left;
    int label=mix(bg,white,.71),amount=s.cost?0xADF2D6:muted;
    if(s.antigravity && !s.context && !s.cost && !s.toolCalls){
        if(waiting){
            box(left,base-(big?26:19),width,big?35:25,statusColor(Waiting));
            text(s.actionText,(left+end)/2,base,big?20:17,width-10,0x2B210D,B,1);
        }else if(s.steps){
            NSString *key=s.workers?@"Workers":s.subagent?@"Project":s.backgroundTasks?@"Tasks":@"Role";
            NSString *value=s.workers?[NSString stringWithFormat:@"%lu/%lu active",s.activeWorkers,s.workers]:
                            s.subagent?s.project?:@"Local":
                            s.backgroundTasks?[NSString stringWithFormat:@"%lu background",s.backgroundTasks]:@"Main agent";
            int gap=ceil(measured(key,big?21:18,M))+10;
            text(key,left,base,big?21:18,gap-10,label,M,0);
            text(value,end,base,big?23:20,width-gap,lilac,B,2);
        }
        return;
    }
    NSString *usd=s.cost.amount?:@"—";
    if(hideTools && !waiting){
        text(@"Est. API cost",left,base,big?23:19,width/2,label,M,0);
        text(usd,end,base,big?28:22,width/2-4,amount,B,2);
        return;
    }
    int gap=big?10:8;
    int split=left+(int)round(width*(waiting?.53:.445));
    int rhs=end-split-gap;
    int size=big?25:21;
    NSString *estimate=@"API est.";
    int tag=big?(width<310?17:19):16;
    if(waiting && rhs<150)estimate=@"Est.";
    int costLabel=ceil(measured(estimate,tag,M));
    int valueWidth=rhs-costLabel-5;
    double natural=measured(usd,size,B);
    if(natural>valueWidth*1.10)size=MAX(13,(int)floor(size*valueWidth*1.10/natural));
    int cashWidth=MIN(valueWidth,(int)ceil(measured(usd,size,B)));
    text(estimate,end-cashWidth-5,base,tag,costLabel,label,M,2);
    text(usd,end,base,size,cashWidth,amount,B,2);
    if(waiting){
        int gold=statusColor(Waiting),h=big?35:25;
        box(left,base-(big?26:19),split-left-3,h,gold);
        text(s.actionText,(left+split-3)/2,base,big?19:16,split-left-11,0x2B210D,B,1);
    }else{
        int span=split-left-gap;
        int callSize=big?23:20;
        int n=MIN((int)ceil(measured(s.toolText,callSize,B)),span*2/5);
        int available=span-n-6;
        int callLabel=big?20:17;
        if(measured(@"Tool calls",callLabel,M)>available*1.1)callLabel=MAX(14,available/4);
        text(@"Tool calls",left,base,callLabel,available,label,M,0);
        text(s.toolText,split-gap,base,callSize,n,0xDBE6F4,B,2);
        box(split,base-(big?19:15),2,big?22:18,mix(bg,muted,.42));
    }
}
// Claude Code auto-compacts at about 92% of its window, so Claude warns
// earlier than Codex, whose window already excludes its reserve.
int contextLevel(Session *s) {
    ContextUsage *c=s.context;
    if(!c.used || c.window.integerValue<=0)return 0;
    // Whole percents, so 85% means 85% on every window size.
    long long percent=c.used.longLongValue*100/c.window.longLongValue;
    BOOL claude=s.provider==ProviderClaude;
    long long warn=claude?75:85,critical=claude?85:95;
    return percent>=critical?2:percent>=warn?1:0;
}
static void contextLine(Session *s,int left,int end,int base,int bg,BOOL big) {
    if(s.antigravity && !s.context){
        if(s.steps){
            text(@"Steps",left,base,big?24:20,85,muted,B,0);
            text(s.steps.stringValue,end,base,big?29:24,end-left-92,lilac,B,2);
        }else text(s.activity,(left+end)/2,base,big?22:18,end-left,muted,M,1);
        box(left,base+(big?14:9),end-left,2,mix(bg,lilac,.30));
        return;
    }
    ContextUsage *c=s.context;
    BOOL known=c.used && c.window.integerValue>0;
    double fraction=known?MIN(1.,c.used.doubleValue/c.window.doubleValue):0.;
    int accent=s.codex?0x66DEFF:s.antigravity?lilac:0xFFAC85;
    int level=contextLevel(s);
    if(level==2)accent=0xFF837D;
    else if(level==1)accent=0xFFD75B;
    int labelSize=big?24:20;
    text(@"Tokens",left,base,labelSize,big?85:73,muted,B,0);
    int space=end-left-(big?95:79);
    NSString *used=c.usedText?:@"—";
    NSString *rest=[@" / " stringByAppendingString:c.windowText?:@"—"];
    int size=big?29:24;
    double len=measured([used stringByAppendingString:rest],size,B);
    if(len>space)size=MAX(14,(int)floor(size*space/len));
    int suffix=ceil(measured(rest,size,B));
    text(used,end-suffix,base,size,space-suffix,c.used?accent:muted,B,2);
    text(rest,end,base,size,suffix,0xCBDAED,B,2);
    int y=base+(big?13:8),h=big?6:4;
    box(left,y,end-left,h,mix(bg,muted,.26));
    if(fraction>0)box(left,y,MAX(2,(int)round((end-left)*fraction)),h,accent);
}
static void statusLine(Session *s,int x,int width,int y,int bg,int frame,double now,BOOL big) {
    BOOL narrow=width<320;
    y-=big?10:7;
    int margin=narrow?14:(width<=355?20:26),span=MIN(width-2*margin,big?355:420);
    int left=x+(big?(width-span)/2:margin);
    int end=big?left+span:x+width-margin;
    BOOL completed=s.completedAt>0;
    int ink=completed?mint:statusColor(s.phase);
    contextLine(s,left,end,y-(big?56:34),bg,big);
    BOOL compactCard=big && width<365;
    int ra=compactCard?14:big?16:(narrow?11:13);
    symbol(s,left+ra,y,ra,ink,bg,frame);
    BOOL descriptive=big&&width>=365;
    NSString *timer=descriptive?longAge(s,now):ageFor(s,now);
    int tw=descriptive?124:narrow?77:compactCard?90:96;
    BOOL priority=(s.phase==Waiting || s.phase==Failed || completed);
    int nameLeft=left+2*ra+(descriptive?13:10);
    int space=end-tw-nameLeft-10;
    NSString *label=completed?@"Done":phaseName(s.phase);
    int size=big?35:narrow?26:32;
    // "Needs you" must stay intact beside even the longest elapsed time.
    if(s.phase==Waiting)size=MIN(size,(int)floor(size*space*1.07/measured(label,size,B)));
    text(label,nameLeft,y+(big?11:10),size,space,ink,B,0);
    text(timer,end,y+11,compactCard?27:big?30:narrow?24:28,tw,priority?ink:0xC4D3E5,CODE,2);
    detailLine(s,left,end,y+(big?51:36),bg,big);
}
static void largeAgent(Session *s,int x,int width,int bg,int frame,double now) {
    int mid=x+width/2,a=statusColor(s.phase);
    BOOL working=s.phase==Working,alert=s.phase==Waiting||s.phase==Failed;
    int seed=(int)(identity(s)%137);
    double t=(frame+seed)/15.;
    int color1=s.codex?0x55D7FA:providerColor(s.provider);
    if (alert)color1=a;
    // A low intensity pool of light behind each animated character.
    double pulse=0.5-0.5*cos(t*4.7);
    if (alert){
        bg=mix(bg,a,s.phase==Waiting?.115:.09);
        box(x+2,82,width-3,H-82,bg);
        box(x+2,82,7,H-82,a);
        box(x+2,H-6,width-3,6,a);
    }
    int light=mix(bg,color1,(working||alert)?0.082+0.028*pulse:0.045);
    for(int i=0;i<120;i++)box(x+(alert?9:2),83+i,width-(alert?10:3),1,mix(bg,light,i/120.));
    for(int i=0;i<96;i++)box(x+(alert?9:2),203+i,width-(alert?10:3),1,mix(light,bg,i/96.));
    if(s.phase==Waiting){
        box(x+width-8,82,6,H-82,a);
        box(x+2,82,width-3,5,a);
    }
    if (working||alert){
        for(int i=0;i<4;i++){
            double phase=fmod(t*0.46+i*0.27,1);
            double scale=sin(M_PI*phase);
            int xx=mid+((i%2)?1:-1)*(width/2-22-(i/2)*22);
            int yy=234-phase*110;
            sparkle(xx,yy,2+scale*4,mix(bg,color1,scale*0.77));
        }
    }
    // Preserve crisp pixel edges by scaling the small sprites as a unit.
    double zoom=width>=378 ? 1.64 : 1.52;
    if(width>=580 && !alert)zoom=1.7;
    int ox=working?78:(s.phase==Shell?70:alert?59:42);
    CGContextSaveGState(ctx);
    // A jumping character's hat can extend up to 20 sprite pixels above its origin.
    double origin=MAX(213-60*zoom,88+(alert?20:working?17:13)*zoom);
    CGContextTranslateCTM(ctx,round(mid-ox*zoom),round(origin));
    CGContextScaleCTM(ctx,zoom,zoom);bot(0,0,s,frame);
    CGContextRestoreGState(ctx);
    if (s.completedAt>0) {
        // A completion check drawn only for a newly idle session.
        int y=146-(int)round(5*fabs(sin((now-s.completedAt)*3)));
        for(int i=0;i<=3;i++)box(mid+89+i*4,y+i*4,6,6,mint);
        for(int i=0;i<=7;i++)box(mid+101+i*4,y+12-i*4,6,6,mint);
    }
    title(s.label,mid,274,46,width-48,1);
    NSString *idText=s.identifier;
    if(s.antigravity && s.steps){
        if(s.workers){
            NSString *wk=[NSString stringWithFormat:@"%lu/%lu workers",s.activeWorkers,s.workers];
            idText=(s.activity.length && !alert)?[NSString stringWithFormat:@"%@ · %@",s.activity,wk]
                                                :[NSString stringWithFormat:@"%@ · %@",wk,s.tag];
        }else if(s.subagent && s.project.length){
            idText=(s.activity.length && !alert)?[NSString stringWithFormat:@"%@ · %@",s.activity,s.project]
                                                :[NSString stringWithFormat:@"%@ · %@",s.project,s.tag];
        }else if(s.activity.length && !alert){
            idText=[NSString stringWithFormat:@"%@ · %@",s.activity,s.tag];
        }
    }else if(s.activity.length && !alert && !s.antigravity){
        idText=[NSString stringWithFormat:@"%@ · %@",s.activity,s.tag];
    }
    text(idText,mid,309,26,width-44,muted,CODE,1);
    statusLine(s,x,width,420,bg,frame,now,YES);
}
static void group(NSArray<Session *> *agents,Provider provider,int x,int width,int cols,int page,double now,int frame) {
    int bg=provider==ProviderCodex?0x0C1D30:provider==ProviderAntigravity?0x16152A:0x101725;
    box(x,0,width,H,bg);
    box(x,79,width,3,provider==ProviderCodex?0x276A84:provider==ProviderAntigravity?0x7962A8:0x844D3E);
    if (!agents.count) {
        text(width<350?@"None open":@"No open sessions",x+width/2,287,35,width-42,muted,M,1);return;
    }
    int pages=(int)(agents.count+cols*2-1)/(cols*2),start=(page%pages)*cols*2;
    int count=MIN((int)agents.count-start,cols*2);
    int rows=count<=cols?1:2;
    for(int j=0;j<count;j++) {
        int col=j%cols,row=j/cols;
        int num=MIN(cols,count-row*cols);
        int left=x+col*width/num,top=82+row*398/rows,w=(col+1)*width/num-col*width/num,h=398/rows;
        if (col) box(left,top+14,2,h-28,0x293647);
        if (row) box(left+14,top,w-28,2,0x293647);
        if (start+j>=(int)agents.count) continue;
        Session *s=agents[start+j];
        if (rows==1) { largeAgent(s,left,w,bg,frame,now);continue; }
        int a=statusColor(s.phase),mid=top+h/2;
        int panel=bg;
        BOOL alert=s.phase==Waiting||s.phase==Failed;
        if (alert){
            panel=mix(bg,a,0.105);
            box(left+4,top+3,w-7,h-6,panel);
            if(s.phase==Waiting){
                box(left+3,top+1,4,h-2,a);
                box(left+3,top+1,w-6,3,a);
                box(left+3,top+h-4,w-6,3,a);
                box(left+w-6,top+1,3,h-2,a);
            }
        }
        if(s.phase==Working||alert)box(left+3,mid-77,5,154,a);
        int px=left+(w<320?14:w<=355?20:26);
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx,px,top+(alert?18:15));
        CGContextScaleCTM(ctx,.68,.68);
        bot(0,0,s,frame);
        CGContextRestoreGState(ctx);
        NSString *badge=s.tag;
        int badgeColor=muted;
        if(s.activity.length && w>330 && !alert && (!s.antigravity || s.steps)){
            badge=s.activity;
            badgeColor=s.phase==Working?a:muted;
        }else if(s.antigravity && s.workers && w>=310){
            badge=[NSString stringWithFormat:@"%lu/%lu wk",s.activeWorkers,s.workers];
            badgeColor=lilac;
        }else if(s.antigravity && w>=390){
            badge=s.identifier;
        }
        text(badge,left+w-16,top+45,w<320?22:26,w-(px-left)-140,badgeColor,CODE,2);
        title(s.label,px,top+90,w<320?31:33,w-2*(px-left),0);
        statusLine(s,left,w,mid+61,panel,frame,now,NO);
    }
}
static void headerGroup(NSArray<Session *> *agents,Provider provider,int left,int right,BOOL dense) {
    int accent=providerColor(provider);
    int width=right-left;
    int nameX=left+(dense?72:88),nameSize=dense?36:46;
    NSString *name=providerName(provider);
    int countX=dense?nameX+(int)ceil(measured(name,nameSize,B))+12:left+(provider==ProviderCodex?242:260);
    NSString *num=[NSString stringWithFormat:@"%lu",agents.count];
    int numSize=dense?34:39,gap=dense?20:40,stateSize=dense?25:30;
    int numWidth=ceil(measured(num,numSize,CODE));
    NSUInteger counters[7]={0};
    for(Session *s in agents)counters[s.phase]++;
    const Phase order[]={Waiting,Failed,Working,Shell,Idle,Paused,Open};
    NSArray *verbs=@[@"open",@"idle",@"shell",@"working",@"waiting",@"failed",@"paused"];
    int firstLen=0;
    for(int i=0;i<7 && !firstLen;i++)if(counters[order[i]])
        firstLen=(int)ceil(measured([NSString stringWithFormat:@"%lu %@",counters[order[i]],verbs[order[i]]],stateSize,M));
    // A narrow group drops the provider name, keeping its mark and color,
    // when that is what it takes to show what its sessions are doing.
    // Same test as the loop below: a label may shrink to 84% of its width.
    BOOL (^fits)(int)=^BOOL(int x){return firstLen && right-x-17>=firstLen*.84;};
    BOOL compact=(dense || width<424) && !fits(countX+numWidth+gap) && fits(nameX+numWidth+gap);
    if(compact)countX=nameX;
    mark(provider,left+(dense?16:28),40,accent);
    if(!compact)text(name,nameX,dense?52:55,nameSize,dense?countX-nameX-10:157,white,B,0);
    text(num,countX,dense?52:54,numSize,66,accent,CODE,0);
    int start=countX+numWidth+gap;
    if((width<424 && !fits(start))||!agents.count)return;
    int x=start;
    for(int i=0;i<7;i++){
        Phase phase=order[i];
        if(!counters[phase])continue;
        NSString *summary=[NSString stringWithFormat:@"%lu %@",counters[phase],verbs[phase]];
        int len=(int)ceil(measured(summary,stateSize,M));
        if(x>start){
            int space=dense?24:32;
            if(x+len+space+19>right)break;
            dot(x+space/2,41,3,0x60738E);x+=space;
        }
        int remaining=right-x-17;
        if(remaining<len*.84)break;
        text(summary,x,dense?49:51,stateSize,remaining,statusColor(phase),M,0);
        x+=len;
    }
}
// The banner stays visible even if the affected card is on a different page.
// Rotate by wall time so reduced-motion mode cannot skip every other request.
static void requestHeader(NSArray<Session *> *requests,double now,int right) {
    NSUInteger n=requests.count,index=((NSUInteger)(now/4))%n;
    Session *s=requests[index];
    int gold=statusColor(Waiting),dark=0x2B210D,accent=providerColor(s.provider);
    box(0,0,right,79,0x2D271B);
    box(0,0,326,79,gold);
    dot(45,39,23,dark);
    text(@"!",45,53,39,28,gold,B,1);
    NSString *count=n==1?@"Needs you":[NSString stringWithFormat:@"%lu need you",n];
    text(count,84,54,43,225,dark,B,0);
    mark(s.provider,349,40,accent);
    int divider=s.antigravity?650:576;
    text(providerName(s.provider),411,54,40,divider-428,accent,B,0);
    box(divider,18,2,43,0x786441);
    title(s.label,divider+26,54,43,1040-divider,0);
    text(s.identifier,1312,51,29,226,0xF7E6C2,CODE,2);
    box(1336,18,2,43,0x786441);
    text(s.actionText,1497,52,34,285,gold,B,1);
}
// Keep the estimate inside the clock column, even when an alert fills the banner.
static void clockColumn(Roster *r,double now,int left) {
    NSDateComponents *comp=[NSCalendar.currentCalendar components:NSCalendarUnitHour|NSCalendarUnitMinute|NSCalendarUnitSecond fromDate:[NSDate dateWithTimeIntervalSince1970:now]];
    NSString *tm=[NSString stringWithFormat:@"%ld:%02ld:%02ld %@",(long)((comp.hour+11)%12+1),(long)comp.minute,(long)comp.second,comp.hour>=12?@"PM":@"AM"];
    int center=(left+W)/2;
    text(tm,center,r.count?33:52,32,221,white,CODE,1);
    if(!r.count)return;
    NSString *price=todayCostText(r)?:@"—";
    int label=ceil(measured(@"Est. today",21,M)),gap=10;
    int available=W-left-30-label-gap;
    double natural=measured(price,27,B);
    int size=MAX(13,MIN(27,(int)floor(27*available*1.12/MAX(1.,natural))));
    int width=MIN(available,(int)ceil(natural*size/27.));
    int x=center-(label+gap+width)/2;
    text(@"Est. today",x,64,21,label,muted,M,0);
    text(price,x+label+gap,65,size,width,0xADF2D6,B,0);
}
static void header(Roster *r,double now,int split,int page,int pages) {
    NSUInteger pending=[r countFor:Waiting],failed=[r countFor:Failed];
    int left=W-260;
    box(0,0,W,79,0x0B1422);
    clockColumn(r,now,left);
    box(left,22,2,36,0x46586F);
    if(pending){
        requestHeader(r.waiting,now,left);
        return;
    }
    if (pages>1) {
        NSString *position=[NSString stringWithFormat:@"%d/%d",page%pages+1,pages];
        text(position,left-23,52,30,101,white,CODE,2);
        left-=ceil(measured(position,30,CODE))+46;
        box(left,22,2,36,0x46586F);
    }
    if (r.warning.length) {
        text(r.warning,left-28,52,29,388,0xFFD965,M,2);left-=435;
    } else if(failed) {
        NSString *problem=[NSString stringWithFormat:@"%lu %@",failed,failed==1?@"error":@"errors"];
        text(problem,left-25,51,30,158,statusColor(Failed),M,2);
        left-=ceil(measured(problem,30,M))+42;
    } else {
        NSString *total=[NSString stringWithFormat:@"%lu open",r.count];
        text(total,left-25,52,32,160,0xE0EAF5,M,2);
        left-=ceil(measured(total,32,M))+53;
    }
    box(left,22,2,36,0x334254);
    if(r.antigravity.count){
        int groups=1+(r.codex.count>0)+(r.claude.count>0);
        // Reserve a little more width for the longer Antigravity name.
        int span=(left-64)/groups,x=0;
        for(NSArray<Session *> *agents in r.groups){
            if(!agents.count)continue;
            if(x)box(x-1,16,2,48,0x334254);
            int end=agents.firstObject.antigravity?left:x+span;
            headerGroup(agents,agents.firstObject.provider,x,end,YES);
            x=end;
        }
        return;
    }
    int boundary=MIN(left-332,MAX(332,split));
    headerGroup(r.codex,ProviderCodex,0,boundary,NO);
    headerGroup(r.claude,ProviderClaude,boundary,left,NO);
    box(boundary-1,16,2,48,0x334254);
}
static CGContextRef bitmap(int w,int h) {
    CGColorSpaceRef cs=CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c=CGBitmapContextCreate(NULL,w,h,8,w*4,cs,kCGImageAlphaNoneSkipLast|kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);return c;
}
CGImageRef drawBoard(Roster *r,NSTimeInterval now,NSUInteger frame) {
    hideTools=r.hideTools;
    ctx=bitmap(W,H);
    CGContextTranslateCTM(ctx,0,H);CGContextScaleCTM(ctx,1,-1);
    // Keep the original two lanes when Antigravity is absent. With a third
    // provider, use every available column for sessions instead of empty lanes.
    NSArray<NSArray<Session *> *> *groups=r.groups;
    Provider providers[]={ProviderCodex,ProviderClaude,ProviderAntigravity};
    int cols[3],total=0,limit=r.count<=12?7:6;
    for(int i=0;i<3;i++){
        cols[i]=MAX((int)groups[i].count,r.antigravity.count || i==2?0:1);
        total+=cols[i];
    }
    if(total>6){
        total=0;
        for(int i=0;i<3;i++){cols[i]=(cols[i]+1)/2;total+=cols[i];}
    }
    while(total>limit){
        int largest=0;
        for(int i=1;i<3;i++)if(cols[i]>=cols[largest])largest=i;
        cols[largest]--;total--;
    }
    int page=(int)(frame/120);
    int pages=1,start=0;
    for(int i=0;i<3;i++){
        if(!cols[i])continue;
        int x=W*start/total;
        start+=cols[i];
        group(groups[i],providers[i],x,W*start/total-x,cols[i],page,now,(int)frame);
        if(x)box(x-2,0,4,H,0x334453);
        pages=MAX(pages,(int)(groups[i].count+cols[i]*2-1)/(cols[i]*2));
    }
    header(r,now,W*cols[0]/total,page,pages);
    CGImageRef im=CGBitmapContextCreateImage(ctx);CGContextRelease(ctx);ctx=NULL;
    return im;
}

NSData *encodeFrame(CGImageRef img,BOOL portrait) {
    CGImageRef out=img;
    if(portrait){
        CGContextRef c=bitmap(H,W);
        // A board from drawBoard is copied pixel for pixel, a quarter turn
        // counterclockwise. Any other image takes the general drawing path.
        CFDataRef pixels=NULL;
        if(CGImageGetWidth(img)==(size_t)W && CGImageGetHeight(img)==(size_t)H && CGImageGetBitsPerPixel(img)==32 &&
           CGImageGetBitmapInfo(img)==CGBitmapContextGetBitmapInfo(c))
            pixels=CGDataProviderCopyData(CGImageGetDataProvider(img));
        vImage_Buffer from={(void *)(pixels?CFDataGetBytePtr(pixels):NULL),H,W,CGImageGetBytesPerRow(img)};
        vImage_Buffer to={CGBitmapContextGetData(c),W,H,CGBitmapContextGetBytesPerRow(c)};
        const uint8_t black[4]={0};
        if(!pixels || (size_t)CFDataGetLength(pixels)<from.rowBytes*H ||
           vImageRotate90_ARGB8888(&from,&to,kRotate90DegreesCounterClockwise,black,kvImageNoFlags)!=kvImageNoError){
            CGContextTranslateCTM(c,H,0);CGContextRotateCTM(c,M_PI_2);
            CGContextDrawImage(c,CGRectMake(0,0,W,H),img);
        }
        if(pixels)CFRelease(pixels);
        out=CGBitmapContextCreateImage(c);CGContextRelease(c);
    }
    NSMutableData *data=[NSMutableData data];
    CGImageDestinationRef dest=CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,portrait?CFSTR("public.jpeg"):CFSTR("public.png"),1,NULL);
    NSDictionary *opts=@{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality:@0.91};
    CGImageDestinationAddImage(dest,out,(__bridge CFDictionaryRef)opts);
    BOOL ok=CGImageDestinationFinalize(dest);
    CFRelease(dest);
    if(portrait) CGImageRelease(out);
    return ok?data:nil;
}
