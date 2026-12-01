"""OmniTool backend (FastAPI + SQLite). Run: uvicorn server:app --host 0.0.0.0 --port 8001"""
import asyncio, base64, io, os, re, sqlite3, subprocess, tempfile, time, uuid
from datetime import datetime, timezone
from pathlib import Path

import jwt, pymupdf, qrcode
from fastapi import APIRouter, Depends, FastAPI, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse
from PIL import Image
from pydantic import BaseModel
from starlette.concurrency import run_in_threadpool
from starlette.datastructures import UploadFile

HERE = Path(__file__).parent
DB_PATH = Path(os.environ.get("OMNITOOL_DB", HERE / "omnitool.db"))
MEDIA = HERE / "media"; MEDIA.mkdir(exist_ok=True)
SECRET = os.environ.get("JWT_SECRET", "change-me-in-production")
now = lambda: datetime.now(timezone.utc).isoformat()

# ---------- database ----------
def q(sql, args=(), one=False):
    c = sqlite3.connect(DB_PATH); c.row_factory = sqlite3.Row
    try:
        cur = c.execute(sql, args); c.commit()
        rows = [dict(r) for r in cur.fetchall()] if cur.description else []
        return (rows[0] if rows else None) if one else rows
    finally:
        c.close()

for stmt in [
    "create table if not exists users(id text primary key, name text, currency text default 'INR')",
    "create table if not exists notes(id text primary key, user_id text, title text, content text, pinned int, color text, updated_at text)",
    "create table if not exists expenses(id text primary key, user_id text, title text, amount real, category text, kind text, date text, note text)",
]:
    q(stmt)

# ---------- auth ----------
def current_user(request: Request):
    h = request.headers.get("authorization", "")
    if not h.startswith("Bearer "):
        raise HTTPException(401, "Please sign in")
    try:
        uid = jwt.decode(h[7:], SECRET, algorithms=["HS256"])["sub"]
    except Exception:
        raise HTTPException(401, "Session expired")
    u = q("select * from users where id=?", (uid,), one=True)
    if not u:
        raise HTTPException(401, "Unknown user")
    return u

api = APIRouter(prefix="/api")

@api.get("/")
def health():
    return {"ok": True}

class LoginIn(BaseModel):
    name: str

@api.post("/auth/login")
def login(b: LoginIn):
    name = b.name.strip()
    if not name:
        raise HTTPException(400, "Please enter your name")
    u = q("select * from users where lower(name)=lower(?)", (name,), one=True)
    if not u:
        uid = str(uuid.uuid4())
        q("insert into users(id,name,currency) values(?,?,'INR')", (uid, name))
        u = q("select * from users where id=?", (uid,), one=True)
    token = jwt.encode({"sub": u["id"], "exp": int(time.time()) + 365 * 86400}, SECRET, algorithm="HS256")
    return {"token": token, "user": u}

@api.get("/auth/me")
def me(user=Depends(current_user)):
    return user

class CurrencyIn(BaseModel):
    currency: str

@api.put("/auth/currency")
def set_currency(b: CurrencyIn, user=Depends(current_user)):
    q("update users set currency=? where id=?", (b.currency, user["id"]))
    return q("select * from users where id=?", (user["id"],), one=True)

# ---------- notes ----------
class NoteIn(BaseModel):
    title: str = ""
    content: str = ""
    pinned: bool = False
    color: str = "#E1EDE2"

def note_out(r):
    return {**r, "pinned": bool(r["pinned"])}

@api.get("/notes")
def list_notes(user=Depends(current_user)):
    rows = q("select * from notes where user_id=? order by pinned desc, updated_at desc", (user["id"],))
    return [note_out(r) for r in rows]

@api.post("/notes")
def add_note(b: NoteIn, user=Depends(current_user)):
    nid = str(uuid.uuid4())
    q("insert into notes values(?,?,?,?,?,?,?)", (nid, user["id"], b.title, b.content, int(b.pinned), b.color, now()))
    return note_out(q("select * from notes where id=?", (nid,), one=True))

@api.put("/notes/{nid}")
def edit_note(nid: str, b: NoteIn, user=Depends(current_user)):
    q("update notes set title=?,content=?,pinned=?,color=?,updated_at=? where id=? and user_id=?",
      (b.title, b.content, int(b.pinned), b.color, now(), nid, user["id"]))
    return {"ok": True}

@api.delete("/notes/{nid}")
def del_note(nid: str, user=Depends(current_user)):
    q("delete from notes where id=? and user_id=?", (nid, user["id"]))
    return {"ok": True}

# ---------- expenses ----------
class ExpenseIn(BaseModel):
    title: str
    amount: float
    category: str = "Other"
    kind: str = "expense"
    date: str
    note: str = ""

@api.get("/expenses")
def list_expenses(user=Depends(current_user)):
    return q("select * from expenses where user_id=? order by date desc, rowid desc", (user["id"],))

@api.post("/expenses")
def add_expense(b: ExpenseIn, user=Depends(current_user)):
    if b.amount <= 0:
        raise HTTPException(400, "Amount must be greater than 0")
    eid = str(uuid.uuid4())
    q("insert into expenses values(?,?,?,?,?,?,?,?)", (eid, user["id"], b.title, b.amount, b.category, b.kind, b.date, b.note))
    return q("select * from expenses where id=?", (eid,), one=True)

@api.delete("/expenses/{eid}")
def del_expense(eid: str, user=Depends(current_user)):
    q("delete from expenses where id=? and user_id=?", (eid, user["id"]))
    return {"ok": True}

# ---------- file helpers ----------
def result(filename, mime, data: bytes, **extra):
    return {"filename": filename, "mime": mime, "size": len(data), "data": base64.b64encode(data).decode(), **extra}

async def read_form(request: Request):
    form = await request.form()
    fields, files = {}, []
    for k, v in form.multi_items():
        if isinstance(v, UploadFile):
            files.append((v.filename or k, await v.read()))
        else:
            fields[k] = str(v)
    return fields, files

def open_pdf(data: bytes):
    try:
        return pymupdf.open(stream=data, filetype="pdf")
    except Exception:
        raise HTTPException(400, "That file is not a readable PDF")

def parse_pages(spec: str, total: int):
    idx = []
    for part in re.split(r"[,\s]+", spec.strip()):
        if not part:
            continue
        m = re.fullmatch(r"(\d+)(?:-(\d+))?", part)
        if not m:
            raise HTTPException(400, f"Bad page range: {part}")
        a, b = int(m[1]), int(m[2] or m[1])
        if a < 1 or b < a or b > total:
            raise HTTPException(400, f"Pages must be between 1 and {total}")
        idx += list(range(a - 1, b))
    if not idx:
        raise HTTPException(400, "Enter pages like 1-3,5")
    return idx

# ---------- PDF tools ----------
def _merge(files):
    out = pymupdf.open()
    for _, d in files:
        out.insert_pdf(open_pdf(d))
    return out.tobytes(garbage=3, deflate=True)

@api.post("/pdf/merge")
async def pdf_merge(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if len(files) < 2:
        raise HTTPException(400, "Pick at least 2 PDFs to merge")
    return result("merged.pdf", "application/pdf", await run_in_threadpool(_merge, files))

def _compress(data):
    doc = open_pdf(data)
    try:
        doc.rewrite_images(dpi_threshold=150, dpi_target=110, quality=55)
    except Exception:
        pass
    out = doc.tobytes(garbage=4, deflate=True, deflate_images=True, deflate_fonts=True, clean=True)
    return out if len(out) < len(data) else data

@api.post("/pdf/compress")
async def pdf_compress(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    data = files[0][1]
    out = await run_in_threadpool(_compress, data)
    return result("compressed.pdf", "application/pdf", out, original_size=len(data),
                  saved_percent=round(100 * (1 - len(out) / len(data)), 1))

def _split(data, spec):
    doc = open_pdf(data)
    doc.select(parse_pages(spec, doc.page_count))
    return doc.tobytes(garbage=3, deflate=True)

@api.post("/pdf/split")
async def pdf_split(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    out = await run_in_threadpool(_split, files[0][1], fields.get("pages", ""))
    return result("selected_pages.pdf", "application/pdf", out)

def _img2pdf(files):
    out = pymupdf.open()
    for name, d in files:
        try:
            im = Image.open(io.BytesIO(d)).convert("RGB")
        except Exception:
            raise HTTPException(400, f"{name} is not a supported image")
        buf = io.BytesIO(); im.save(buf, "JPEG", quality=90)
        img = pymupdf.open(stream=buf.getvalue(), filetype="jpeg")
        out.insert_pdf(pymupdf.open("pdf", img.convert_to_pdf()))
    return out.tobytes(deflate=True)

@api.post("/pdf/images-to-pdf")
async def images_to_pdf(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick at least one image")
    return result("images.pdf", "application/pdf", await run_in_threadpool(_img2pdf, files))

def pdf_text(data):
    return "\n\n".join(p.get_text() for p in open_pdf(data)).strip()

@api.post("/pdf/extract-text")
async def extract_text(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    text = await run_in_threadpool(pdf_text, files[0][1])
    if not text:
        raise HTTPException(400, "No selectable text found (it may be a scanned PDF)")
    return result("extracted.txt", "text/plain", text.encode(), text=text)

@api.post("/pdf/translate")
async def translate(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a PDF")
    lang = fields.get("language", "").strip() or "Hindi"
    text = await run_in_threadpool(pdf_text, files[0][1])
    if not text:
        raise HTTPException(400, "No selectable text found (it may be a scanned PDF)")
    key = os.environ.get("EMERGENT_LLM_KEY")
    if not key:
        raise HTTPException(500, "EMERGENT_LLM_KEY is not set on the server")
    from emergentintegrations.llm.chat import LlmChat, UserMessage
    parts = []
    for i in range(0, min(len(text), 15000), 3000):
        chat = LlmChat(api_key=key, session_id=str(uuid.uuid4()),
                       system_message="You are a precise translator. Output only the translation and keep paragraph breaks."
                       ).with_model("openai", "gpt-4o-mini")
        parts.append(await chat.send_message(UserMessage(text=f"Translate to {lang}:\n\n{text[i:i+3000]}")))
    out = "\n\n".join(parts)
    slug = re.sub(r"\W+", "_", lang)
    return result(f"translated_{slug}.txt", "text/plain", out.encode(), text=out)

# ---------- QR ----------
def _qr(payload, logo=None):
    qr = qrcode.QRCode(error_correction=qrcode.constants.ERROR_CORRECT_H, box_size=12, border=3)
    qr.add_data(payload); qr.make(fit=True)
    img = qr.make_image(fill_color="#263B2B", back_color="white").convert("RGB")
    if logo:
        lg = Image.open(io.BytesIO(logo)).convert("RGBA"); s = img.width // 4; lg.thumbnail((s, s))
        pad = Image.new("RGBA", (lg.width + 16, lg.height + 16), "white"); pad.paste(lg, (8, 8), lg)
        img.paste(pad, ((img.width - pad.width) // 2, (img.height - pad.height) // 2), pad)
    buf = io.BytesIO(); img.save(buf, "PNG")
    return buf.getvalue()

@api.post("/qr")
async def qr_generate(request: Request, user=Depends(current_user)):
    fields, files = await read_form(request)
    text = fields.get("text", "").strip()
    img = files[0][1] if files else None
    if not text and not img:
        raise HTTPException(400, "Type some text or pick an image")
    url = None
    if text:                       # text, or text + image (image becomes the centre logo)
        payload, logo = text, img
    else:                          # image only: host the image, QR points to it
        try:
            im = Image.open(io.BytesIO(img)).convert("RGB")
        except Exception:
            raise HTTPException(400, "Unsupported image")
        mid = uuid.uuid4().hex; im.save(MEDIA / f"{mid}.jpg", "JPEG", quality=88)
        proto = request.headers.get("x-forwarded-proto", "https")
        host = request.headers.get("x-forwarded-host") or request.headers.get("host")
        base = os.environ.get("PUBLIC_BASE_URL") or f"{proto}://{host}"
        url = payload = f"{base}/api/media/{mid}"; logo = None
    try:
        png = await run_in_threadpool(_qr, payload, logo)
    except Exception:
        raise HTTPException(400, "Could not build that QR code (text too long or bad image)")
    return result("qr_code.png", "image/png", png, url=url)

@api.get("/media/{mid}")
def media(mid: str):
    if not re.fullmatch(r"[0-9a-f]{32}", mid) or not (MEDIA / f"{mid}.jpg").exists():
        raise HTTPException(404, "Not found")
    return FileResponse(MEDIA / f"{mid}.jpg", media_type="image/jpeg")

# ---------- Video -> MP3 ----------
def _to_mp3(data, name):
    import imageio_ffmpeg
    ff = imageio_ffmpeg.get_ffmpeg_exe()
    with tempfile.TemporaryDirectory() as d:
        src = os.path.join(d, "in" + (Path(name).suffix or ".mp4")); dst = os.path.join(d, "out.mp3")
        with open(src, "wb") as f:
            f.write(data)
        p = subprocess.run([ff, "-y", "-i", src, "-vn", "-codec:a", "libmp3lame", "-b:a", "192k", dst],
                           capture_output=True, timeout=900)
        if p.returncode != 0 or not os.path.exists(dst):
            raise HTTPException(400, "Could not read audio from this video")
        with open(dst, "rb") as f:
            return f.read()

@api.post("/video/to-audio")
async def video_to_audio(request: Request, user=Depends(current_user)):
    _, files = await read_form(request)
    if not files:
        raise HTTPException(400, "Pick a video")
    name, data = files[0]
    out = await run_in_threadpool(_to_mp3, data, name)
    return result(f"{Path(name).stem or 'audio'}.mp3", "audio/mpeg", out)

app = FastAPI(title="OmniTool")
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["*"], allow_headers=["*"])
app.include_router(api)
