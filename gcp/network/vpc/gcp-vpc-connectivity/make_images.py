#!/usr/bin/env python3
"""GCP VPC and Connectivity cheatsheet — code-drawn, editable text/colors."""
from PIL import Image, ImageDraw, ImageFont
import os

OUT = os.path.join(os.path.dirname(__file__), "images")
os.makedirs(OUT, exist_ok=True)
BOLD = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"
REG = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
SERIF_B = "/usr/share/fonts/opentype/noto/NotoSerifCJK-Bold.ttc"

INK=(26,35,50); NAVY=(13,30,54); BLUE=(37,99,235); TEAL=(13,148,136)
AMBER=(245,158,11); BG=(250,248,243); CARD=(255,255,255); MUTED=(100,116,139)
LINE=(214,208,192); GRID=(236,232,220)
L_TEAL=(224,242,240); L_AMBER=(254,243,199); L_BLUE=(219,234,254)
L_RED=(254,226,226); L_GREEN=(220,242,226); RED=(190,60,50); GREEN=(22,128,74)
PURPLE=(124,58,237); L_PURPLE=(237,233,254)

def F(size,bold=True,serif=False):
    return ImageFont.truetype(SERIF_B if serif else (BOLD if bold else REG),size)
def wrap(d,s,font,max_w):
    lines=[]
    for para in s.split("\n"):
        cur=""
        for ch in para:
            if d.textlength(cur+ch,font=font)<=max_w: cur+=ch
            else: lines.append(cur); cur=ch
        lines.append(cur)
    return lines
def text(d,xy,s,font,fill=INK,max_w=None,lh=1.38):
    x,y=xy
    for ln in (wrap(d,s,font,max_w) if max_w else s.split("\n")):
        d.text((x,y),ln,font=font,fill=fill); y+=int(font.size*lh)
    return y
def rr(d,box,r=22,fill=CARD,outline=LINE,width=2):
    d.rounded_rectangle(box,radius=r,fill=fill,outline=outline,width=width)
def section(d,box,num,title,accent=TEAL):
    rr(d,box,r=26,fill=CARD,outline=accent,width=3)
    x,y=box[0],box[1]
    d.ellipse([x+22,y+20,x+74,y+72],fill=accent)
    d.text((x+48,y+46),str(num),font=F(32),fill=(255,255,255),anchor="mm")
    d.text((x+90,y+24),title,font=F(37),fill=NAVY)
    return x+28,y+92
def chip(d,x,y,s,fill,size=27,fg=(255,255,255)):
    f=F(size); w=int(d.textlength(s,font=f))+40
    d.rounded_rectangle([x,y,x+w,y+size+26],radius=(size+26)//2,fill=fill)
    d.text((x+w/2,y+(size+26)/2),s,font=f,fill=fg,anchor="mm")
    return x+w
def arrow(d,x1,y1,x2,y2,color=MUTED,w=4):
    d.line([(x1,y1),(x2,y2)],fill=color,width=w)
    import math
    ang=math.atan2(y2-y1,x2-x1)
    for da in (2.65,-2.65):
        d.line([(x2,y2),(x2+18*math.cos(ang+da),y2+18*math.sin(ang+da))],fill=color,width=w)
def bullets(d,x,y,items,size=28,max_w=560,gap=10,lh=1.32,color=INK):
    for it in items:
        d.ellipse([x,y+11,x+11,y+22],fill=TEAL)
        y=text(d,(x+26,y),it,F(size,bold=False),fill=color,max_w=max_w-26,lh=lh)+gap
    return y

W,H=2000,3060
img=Image.new("RGB",(W,H),BG); d=ImageDraw.Draw(img)
for gx in range(0,W,56): d.line([(gx,0),(gx,H)],fill=GRID,width=1)
for gy in range(0,H,56): d.line([(0,gy),(W,gy)],fill=GRID,width=1)

# ---------- header ----------
rr(d,[430,36,1570,168],r=34,fill=AMBER,outline=AMBER)
d.text((1000,102),"GCP VPC and Connectivity",font=F(64,serif=True),fill=NAVY,anchor="mm")
d.text((1000,208),"一张图看懂 Project · Shared VPC · PSC · VPC Peering",font=F(36),fill=NAVY,anchor="mm")
d.text((1000,258),"同组织多项目用 Shared VPC ｜ 两网互通用 Peering ｜ 多网传递用 NCC ｜ 只连一个服务用 PSC",
       font=F(29),fill=TEAL,anchor="mm")

# ---------- 1 VPC architecture ----------
x,y=section(d,[48,308,1252,1120],1,"VPC 架构（Global · Multi-Region）",TEAL)
# host project box
rr(d,[x,y,x+1148,y+438],r=22,fill=(240,249,247),outline=TEAL,width=3)
d.text((x+24,y+16),"Host Project（网络归平台团队）",font=F(31),fill=TEAL)
d.text((x+1124,y+16),"VPC network = Global 资源 · 无 VPC 级 CIDR",font=F(27,bold=False),fill=MUTED,anchor="ra")
# two regions
for i,(region,cidr,sub2) in enumerate([
    ("Region A  asia-southeast1","Subnet 10.10.0.0/20","GKE secondary: Pod 10.20.0.0/16 · Svc 10.30.0.0/20"),
    ("Region B  asia-east1","Subnet 10.11.0.0/20","GKE secondary: Pod 10.21.0.0/16 · Svc 10.31.0.0/20")]):
    rx=x+24+i*566
    rr(d,[rx,y+72,rx+534,y+330],r=18,fill=CARD,outline=LINE,width=2)
    d.text((rx+20,y+88),region,font=F(28),fill=BLUE)
    d.text((rx+20,y+132),"Subnet = Regional（跨该 Region 全部 Zone）",font=F(25,bold=False),fill=MUTED)
    rr(d,[rx+20,y+178,rx+514,y+248],r=14,fill=L_BLUE,outline=BLUE,width=2)
    d.text((rx+40,y+192),cidr,font=F(29),fill=NAVY)
    d.text((rx+20,y+262),sub2,font=F(21,bold=False),fill=MUTED)
    d.text((rx+20,y+296),"无 Public / Private 之分：看外部 IP + 防火墙",font=F(23,bold=False),fill=RED)
d.text((x+24,y+356),"↑ 两个 Region 的 Subnet 天然互通（内网 IP），不需要 Peering / 网关",font=F(28),fill=GREEN)
# service projects
sy=y+460
for i,(t,sub,col,lc) in enumerate([
    ("Service Project A","GKE / VM 部署到共享 Subnet",BLUE,L_BLUE),
    ("Service Project B","只管工作负载，不管网络",PURPLE,L_PURPLE),
    ("Service Project C","按 Subnet 授权（IAM）",AMBER,L_AMBER)]):
    sx=x+i*390
    rr(d,[sx,sy,sx+368,sy+118],r=18,fill=lc,outline=col,width=2)
    d.text((sx+20,sy+16),t,font=F(28),fill=NAVY)
    text(d,(sx+20,sy+58),sub,F(24,bold=False),fill=MUTED,max_w=330)
    arrow(d,sx+184,sy-6,sx+184,sy-34,color=col)
d.text((x,sy+132),"Shared VPC：Host 管网络，Service Project 放资源 —— 企业地基",font=F(29),fill=NAVY)
d.text((x,sy+178),"入口 LB + Cloud Armor · 出口 Cloud NAT · IGW 无此资源（默认路由内置）",font=F(27,bold=False),fill=MUTED)

# ---------- 2 Routes ----------
x,y=section(d,[1284,308,1952,700],2,"Routes 路由",BLUE)
bullets(d,x,y,[
    "网络级一套路由，不是每 Subnet 一张表",
    "Subnet 路由自动生成；0.0.0.0/0 → 默认网关",
    "静态路由：指定下一跳（VM / LB / VPN）",
    "动态路由：Cloud Router 学 BGP 路由",
    "策略路由 / NCC 可做更细的流量 steering",
],size=27,max_w=612,gap=8)

# ---------- 3 Firewall ----------
x,y=section(d,[1284,728,1952,1120],3,"Firewall 防火墙",RED)
bullets(d,x,y,[
    "SG + NACL 在 GCP 合并为一层：有状态",
    "按 target tag / service account 选目标",
    "优先级 0–65535，数字小者先匹配",
    "隐含规则：拒绝入站 · 允许出站",
    "组织级 Hierarchical Firewall Policy 兜底",
],size=27,max_w=612,gap=8)

# ---------- 4 private access trio ----------
x,y=section(d,[48,1152,1952,1720],4,"私有访问三兄弟：PGA / PSA / PSC（对应 AWS VPC Endpoints）",PURPLE)
trio=[
    ("Private Google Access","PGA · 子网开关",TEAL,L_TEAL,
     ["Subnet 上打开一个开关","无外部 IP 也能访问 Google API","如 Cloud Storage / BigQuery","≈ AWS Gateway Endpoint 的角色"]),
    ("Private Services Access","PSA · 托管服务接入",BLUE,L_BLUE,
     ["划一段 IP 范围给 Google","底层是到生产者网络的 Peering","Cloud SQL / Memorystore 私有 IP","服务不在你的 Subnet 里"]),
    ("Private Service Connect","PSC · 只连一个服务 ★",AMBER,L_AMBER,
     ["消费者拿到自己 VPC 内的内网 IP","生产者发布 Service Attachment","不交换路由 → IP 可重叠 · 单向","≈ AWS PrivateLink，可跨组织"]),
]
for i,(t,sub,col,lc,items) in enumerate(trio):
    cx=x+i*632
    rr(d,[cx,y,cx+604,y+400],r=20,fill=lc,outline=col,width=3)
    d.text((cx+24,y+20),t,font=F(33),fill=NAVY)
    d.text((cx+24,y+68),sub,font=F(27),fill=col)
    bullets(d,cx+24,y+124,items,size=27,max_w=556,gap=12)
d.text((x,y+424),"记法：访问 Google API 用 PGA · 接托管数据库用 PSA · 连别人发布的一个服务用 PSC",
       font=F(30),fill=NAVY)

# ---------- 5 Peering / 6 NCC / 7 Hybrid ----------
x,y=section(d,[48,1752,660,2300],5,"VPC Peering",TEAL)
rr(d,[x,y,x+252,y+170],r=16,fill=L_TEAL,outline=TEAL,width=2)
d.text((x+20,y+16),"VPC A",font=F(30),fill=NAVY)
d.text((x+20,y+60),"10.10.0.0/16",font=F(26,bold=False),fill=MUTED)
d.text((x+20,y+102),"Subnet 路由互换",font=F(24,bold=False),fill=MUTED)
rr(d,[x+304,y,x+556,y+170],r=16,fill=L_BLUE,outline=BLUE,width=2)
d.text((x+324,y+16),"VPC B",font=F(30),fill=NAVY)
d.text((x+324,y+60),"10.20.0.0/16",font=F(26,bold=False),fill=MUTED)
d.text((x+324,y+102),"可跨 Project / 组织",font=F(24,bold=False),fill=MUTED)
arrow(d,x+258,y+85,x+298,y+85,color=TEAL); arrow(d,x+298,y+105,x+258,y+105,color=TEAL)
bullets(d,x,y+196,[
    "两边各建一条 Peering 才 Active",
    "非传递：A↔B、B↔C 推不出 A↔C",
    "CIDR 不能重叠；不共享防火墙规则",
    "PSC Endpoint 不会经 Peering 传递",
],size=26,max_w=556,gap=8)

x,y=section(d,[692,1752,1308,2300],6,"NCC 中枢",BLUE)
# hub diagram
rr(d,[x+168,y,x+388,y+92],r=18,fill=NAVY,outline=NAVY)
d.text((x+278,y+46),"NCC Hub",font=F(32),fill=(255,255,255),anchor="mm")
for i,lab in enumerate(["VPC Spoke","Hybrid Spoke","Producer Spoke"]):
    sx=x+i*188
    rr(d,[sx,y+150,sx+172,y+226],r=14,fill=L_BLUE,outline=BLUE,width=2)
    d.rounded_rectangle([sx,y+150,sx+172,y+226],radius=14,fill=L_BLUE,outline=BLUE,width=2)
    d.text((sx+86,y+188),lab,font=F(21),fill=NAVY,anchor="mm")
    arrow(d,sx+86,y+144,x+278,y+98,color=BLUE)
bullets(d,x,y+252,[
    "Hub-and-Spoke，解决 Peering 不传递",
    "≈ AWS Transit Gateway 的角色",
    "多 VPC + 本地网络统一接入与路由",
    "支持 PSC 传播、Private NAT（IP 重叠）",
],size=26,max_w=556,gap=8)

x,y=section(d,[1340,1752,1952,2300],7,"Hybrid 混合云",AMBER)
bullets(d,x,y,[
    "本地网络 192.168.0.0/16",
    "HA VPN：IPsec 隧道 + BGP（≈ S2S VPN）",
    "Interconnect：专线（≈ Direct Connect）",
    "Cloud Router：统一交换动态路由",
    "两者都可作为 NCC Hybrid Spoke",
    "DNS：Cloud DNS 转发 / Peering 解析本地",
],size=26,max_w=556,gap=12)

# ---------- 8/9/10/11 ----------
x,y=section(d,[48,2332,660,2820],8,"多 Region 高可用",TEAL)
bullets(d,x,y,[
    "Global Load Balancer：一个 anycast IP",
    "Cloud Armor 在入口做 WAF / 限流",
    "后端跨 Region，故障自动切流",
    "GKE 集群跨 Zone，Subnet 跨 Zone",
    "≈ AWS Multi-AZ，但粒度升到 Region",
],size=26,max_w=556,gap=10)

x,y=section(d,[692,2332,1148,2820],9,"监控与排障",PURPLE)
bullets(d,x,y,[
    "VPC Flow Logs（按 Subnet 开）",
    "→ Cloud Logging / BigQuery 分析",
    "Connectivity Tests：查路径与阻断点",
    "Network Analyzer：配置级告警",
    "≈ Flow Logs + Reachability Analyzer",
],size=25,max_w=400,gap=10)

x,y=section(d,[1180,2332,1564,2820],10,"IP 与 DNS",BLUE)
bullets(d,x,y,[
    "内部 IP / 外部 IP（可预留静态）",
    "Alias IP：一个网卡多个内网 IP",
    "Cloud DNS 私有区域 + 转发",
    "元数据服务器 169.254.169.254",
    "标签 Labels 做组织与成本归属",
],size=25,max_w=328,gap=10)

x,y=section(d,[1596,2332,1952,2820],11,"最佳实践",GREEN)
bullets(d,x,y,[
    "Custom Mode VPC，自己规划 CIDR",
    "默认无外部 IP，出口走 Cloud NAT",
    "防火墙最小权限，按 SA 打目标",
    "环境隔离：prod / non-prod 分 Host",
    "VPC Service Controls 防数据外带",
],size=25,max_w=300,gap=10)

# ---------- footer ----------
rr(d,[48,2852,1952,3008],r=26,fill=NAVY,outline=NAVY)
d.text((1000,2896),"决策公式",font=F(30),fill=AMBER,anchor="mm")
d.text((1000,2954),"Shared VPC 管地基 · Peering 连两网 · NCC 连多网 · PSC 连服务",
       font=F(38),fill=(255,255,255),anchor="mm")

img.save(os.path.join(OUT,"gcp-vpc-connectivity.png"))
print("gcp-vpc-connectivity.png",img.size)


# ---------- cover ----------
img=Image.new("RGB",(1800,766),NAVY); d=ImageDraw.Draw(img)
for i in range(766):
    d.line([(0,i),(1800,i)],fill=(13+int(i*0.015),30+int(i*0.045),54+int(i*0.075)))
rr(d,[1180,96,1690,640],r=32,fill=(20,48,82),outline=(70,120,170),width=3)
d.text((1435,150),"Global VPC",font=F(44),fill=(160,200,235),anchor="mm")
for i,(lab,col) in enumerate([("Region A · Subnet",TEAL),("Region B · Subnet",BLUE),("PSC · Peering · NCC",AMBER)]):
    yy=220+i*128
    d.rounded_rectangle([1240,yy,1630,yy+96],radius=20,fill=col)
    d.text((1435,yy+48),lab,font=F(34),fill=(255,255,255),anchor="mm")
d.text((110,92),"GCP NETWORKING · 一张图",font=F(33),fill=AMBER)
text(d,(108,150),"GCP VPC\n与连接方式",F(96,serif=True),fill=(255,255,255),lh=1.25)
text(d,(112,450),"Shared VPC · PSC · VPC Peering · NCC",F(40,bold=False),fill=(200,215,230))
x=112
for s_,col in [("Global VPC",TEAL),("PSC 三兄弟",BLUE),("决策公式",AMBER)]:
    x=chip(d,x,560,s_,col,size=34)+24
img.save(os.path.join(OUT,"cover.png")); print("cover.png",img.size)

img=Image.new("RGB",(1080,1080),NAVY); d=ImageDraw.Draw(img)
for i in range(1080):
    d.line([(0,i),(1080,i)],fill=(13+int(i*0.01),30+int(i*0.03),54+int(i*0.05)))
d.text((80,84),"GCP NETWORKING",font=F(38),fill=AMBER)
text(d,(78,175),"GCP VPC\n与连接方式",F(104,serif=True),fill=(255,255,255),lh=1.3)
text(d,(82,520),"Shared VPC · PSC\nVPC Peering · NCC",F(48,bold=False),fill=(200,215,230),lh=1.4)
x=82
for s_,col in [("Global VPC",TEAL),("决策公式",AMBER)]:
    x=chip(d,x,760,s_,col,size=36)+24
img.save(os.path.join(OUT,"cover-square.png")); print("cover-square.png",img.size)
