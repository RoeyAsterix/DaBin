"""Build current quick guides from reviewed fictional native assets.

Requires ReportLab and pypdf. The older build_guide.py/copy.json are historical.
"""
from pathlib import Path
import argparse, hashlib, json, shutil
from xml.sax.saxutils import escape
from reportlab.pdfgen import canvas
from reportlab.lib.colors import HexColor
from reportlab.lib.pagesizes import A4, landscape
from reportlab.lib.styles import ParagraphStyle
from reportlab.platypus import Paragraph, Frame
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from pypdf import PdfReader

REPO = Path(__file__).resolve().parents[2]
ASSETS = REPO / 'docs/guide/assets'
INK = HexColor('#242936')
MUTED = HexColor('#56616c')
ACCENT = HexColor('#32684a')
PAPER = HexColor('#fbfbf8')
TEXT=[]

def fonts():
    options=[Path('/System/Library/Fonts/Supplemental'), Path('/usr/share/fonts/truetype/msttcorefonts')]
    folder=next((p for p in options if (p/'Arial.ttf').exists()), None)
    if folder:
        pdfmetrics.registerFont(TTFont('Guide', str(folder/'Arial.ttf')))
        pdfmetrics.registerFont(TTFont('GuideBold', str(folder/'Arial Bold.ttf')))
    else:
        options=[Path('/usr/share/fonts/truetype/dejavu'),Path('/usr/local/share/fonts')]
        folder=next((p for p in options if (p/'DejaVuSans.ttf').exists()), None)
        if folder is None: raise RuntimeError('Install Arial or DejaVu Sans for reproducible guide text.')
        pdfmetrics.registerFont(TTFont('Guide', str(folder/'DejaVuSans.ttf')))
        pdfmetrics.registerFont(TTFont('GuideBold', str(folder/'DejaVuSans-Bold.ttf')))
    pdfmetrics.registerFontFamily('Guide',normal='Guide',bold='GuideBold')

def paragraph(c, text, x, y, width, size=10.5, leading=15, color=INK):
    p=Paragraph(text,ParagraphStyle('p',fontName='Guide',fontSize=size,leading=leading,textColor=color,spaceAfter=0))
    _,height=p.wrap(width,1000)
    assert y-height>36, ('Guide text exceeds page', text)
    p.drawOn(c,x,y-height)
    return y-height

def block(c,title,text,x,y,width,size=10.5):
    TEXT.append(title+'\n'+text)
    y=paragraph(c,escape(title),x,y,width,size=12,leading=16,color=ACCENT)-6
    return paragraph(c,escape(text),x,y,width,size=size,leading=15)-18

def page(c,title,subtitle,number,total,size):
    w,h=size;c.setFillColor(PAPER);c.rect(0,0,w,h,fill=1,stroke=0)
    c.setFillColor(ACCENT);c.setFont('GuideBold',13);c.drawString(38,h-36,'DaBin  /  MAC GUIDE')
    c.setFillColor(INK);c.setFont('GuideBold',25);c.drawString(38,h-74,title)
    paragraph(c,escape(subtitle),38,h-89,w-76,size=10,leading=14,color=MUTED)
    c.setStrokeColor(HexColor('#d7dfd7'));c.line(38,39,w-38,39)
    c.setFont('Guide',8);c.setFillColor(MUTED)
    c.drawString(38,24,'0.4.108 (282) · Local/private testing · 11 December 2026')
    c.drawRightString(w-38,24,f'{number} / {total}')

def image(c,name,x,y,width):
    from reportlab.lib.utils import ImageReader
    reader=ImageReader(str(ASSETS/name));iw,ih=reader.getSize();height=width*ih/iw
    c.drawImage(reader,x,y-height,width=width,height=height,mask='auto')
    return y-height

def quick(path):
    size=landscape(A4);w,h=size
    c=canvas.Canvas(str(path),pagesize=size);c.setTitle('DaBin Quick Guide — local build 282');c.setAuthor('DaBin')
    page(c,'Save it. Find it. Follow through.','Your files, notes and tasks stay together on this Mac.',1,2,size)
    bottom=image(c,'file-card-actions.png',(w-520)/2,h-120,520)
    paragraph(c,'Fictional native file cards: build 282. Hover or keyboard-focus an icon for its label; More (\u2026) keeps extra commands nearby.',38,bottom-7,w-76,size=9,leading=12,color=MUTED)
    top=bottom-40; gap=27; col=(w-76-gap*2)/3
    y=block(c,'1  Give it a project','Choose the project name to create or switch projects. Paste, drop or add a file, link or note. Check the destination before saving.',38,top,col)
    block(c,'Keep the intended copy','Saved copy means DaBin retained a file. Reference only does not. Approval records your choice; it does not create a saved copy.',38,y,col)
    x=38+col+gap
    y=block(c,'2  Use the compact actions','Actions wrap together when the card narrows or text grows. Use the available icons for a saved copy, comments, a thread or a task. Open More for other commands.',x,top,col)
    block(c,'Make a useful next step','Open the task, add comments and plan a deadline or reminder. A focus timer is separate. Complete a task when the work is done; reopen it when needed.',x,y,col)
    x=38+(col+gap)*2
    y=block(c,'3  Find it again','Choose Search DaBin or press Command-K. Try words from a prompt, note, file or transcript, then narrow by project, date, source or type.',x,top,col)
    block(c,'Capture and protect','Auto Capture starts off. Choose clipboard and/or a screenshot folder deliberately. Back up under Settings → Storage. The robot opens your workspace; choose its home in Settings → Buddy.',x,y,col)
    c.showPage()
    page(c,'A small recorder. Context you can inspect.','Transcription, context retrieval, embeddings and AI processing stay on your Mac.',2,2,size)
    x=38;y=h-123
    bottom=image(c,'meeting-ready.png',x,y,234)
    paragraph(c,'Fictional native recorder from build 282. Only recording controls and comments stay in the main panel.',x,bottom-10,234,size=9,leading=12,color=MUTED)
    x=304;col=w-x-38
    y=block(c,'Before recording','Choose a named project, then + → Meeting assistant. The gear opens separate Recording options for audio, a short test, language, title and models. Close options, tell participants and Start recording. Add timestamped comments, then Stop & save. Find the meeting in Captions.',x,y,col)
    y=block(c,'Bring in saved project context','In Recording options, choose Use project context on this Mac. Add an optional agenda, names and terminology, then Review project context. This reads only that project’s saved notes, earlier transcripts and items. During recording it also uses your latest comments. Source review needs no generative AI.',x,y,col)
    top=215;gap=27;col=(w-76-gap*2)/3
    block(c,'Check the transcript','Set up the chosen local speech assets explicitly. English uses optional downloaded models; Hebrew needs macOS 26+ and local speech/translation assets. Play timed passages and correct wording with the pencil.',38,top,col)
    block(c,'Choose AI deliberately','For recaps, enable Settings → AI Tools → Use Apple Intelligence on a supported Mac with macOS 26+. It starts off unless you saved a choice. Turning it off cancels generation. Missing models never trigger cloud fallback.',38+col+gap,top,col)
    block(c,'Review sources and actions','In Recap → Context · On this Mac, inspect the saved background excerpts. Existing meetings stay transcript-only until enabled. Save changes and Refresh draft. Check decisions, clarify names and choose tasks; background is not a new commitment.',38+(col+gap)*2,top,col)
    c.save()

def remarkable(path):
    size=A4;w,h=size;c=canvas.Canvas(str(path),pagesize=size);c.setTitle('DaBin reMarkable Quick Guide — local build 282');c.setAuthor('DaBin')
    page(c,'Keep notebook pages with the work','Local notebook import from a library or an export folder you choose.',1,1,size)
    x=38;col=w-76;y=h-126
    for title,text in [
        ('1  Prepare a local source','Use the reMarkable companion’s local notebook library, or export supported PDFs/images to a folder on this Mac. USB exports can provide an offline source. Unsupported page formats need a PDF export from the companion.'),
        ('2  Connect deliberately','Open Settings → Storage → reMarkable notebooks. Choose the local library or export folder and grant access in the macOS picker. DaBin starts disconnected; it does not ask for your reMarkable account.'),
        ('3  Choose a project','Select which notebooks to import and their destination in DaBin. Check the title and pages of the saved PDF copy. You can keep it with project resources, attach it to a task and add comments.'),
        ('4  Keep the source separate','DaBin watches the chosen folder while connected and refreshes its own PDF copies. It does not write to the source notebooks or send their content to a server. The companion’s own tablet/cloud synchronization uses reMarkable’s service and settings.'),
        ('5  Find and check the copy','Search by the notebook title or available recognized text. Handwriting recognition can be incomplete. Review the page itself before relying on recognized wording; a saved notebook copy is separate from the original.'),
        ('6  Disconnect or back up','Disconnect in Settings to stop watching and remove the saved folder grant. Imported copies stay in DaBin until you remove them. Deleting a source notebook does not delete its saved DaBin copy. Archive backups include saved copies, but not the folder grant; reconnect deliberately after restore.'),
    ]: y=block(c,title,text,x,y,col)
    paragraph(c,'DaBin is an independent app. No affiliation with reMarkable is implied. Import is optional and local; the app does not connect to the reMarkable cloud service.',x,y,col,size=9.5,leading=14,color=MUTED)
    c.save()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output',type=Path,default=REPO/'output/pdf')
    args=parser.parse_args();fonts()
    manifest=json.loads((ASSETS/'provenance.json').read_text())
    for a in manifest['assets']:
        assert hashlib.sha256((ASSETS/a['file']).read_bytes()).hexdigest()==a['sha256'],a['file']
    args.output.mkdir(parents=True,exist_ok=True)
    outputs=[]
    for name,builder,count in [('DaBin-Quick-Guide.pdf',quick,2),('DaBin-reMarkable-Quick-Guide.pdf',remarkable,1)]:
        p=args.output/name;builder(p);assert len(PdfReader(p).pages)==count
        shutil.copy2(p,REPO/'docs'/name)
        outputs.append({'file':'docs/'+name,'pages':count,'sha256':hashlib.sha256(p.read_bytes()).hexdigest(),'visualReview':'pending'})
    copy='DaBin 0.4.108 (282) · Local/private testing · 11 December 2026\n\n'+'\n\n'.join(TEXT)+'\n'
    (REPO/'docs/DaBin-Friendly-Copy.txt').write_text(copy)
    (REPO/'docs/guide/pdf-manifest.json').write_text(json.dumps({'build':282,'outputs':outputs},indent=2)+'\n')
    print(json.dumps(outputs,indent=2))

if __name__=='__main__':main()
