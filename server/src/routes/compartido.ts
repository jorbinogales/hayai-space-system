// Página pública de una tarjeta compartida: /compartido/<token>, sin sesión y solo lectura (sin comentarios). HTML del servidor, sin JavaScript:
// la imagen en grande usa popover nativo. No indexable (X-Robots-Tag + meta) y el token (128 bits) es la única llave: 404 si no existe o se revocó.
import { type Response, Router } from 'express'
import { sharedCard, sharedImage } from '../services/tablero.ts'
import { HttpError, id } from '../util.ts'

export const compartidoRouter = Router()

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => `&#${c.charCodeAt(0)};`)
const PRIORITY: Record<string, string> = { baja: 'Baja', media: 'Media', alta: 'Alta', urgente: 'Urgente' }
const date = (iso: string) => new Date(`${iso}T00:00:00Z`).toLocaleDateString('es-VE', { day: 'numeric', month: 'long', year: 'numeric', timeZone: 'UTC' })

const CSS = `*{box-sizing:border-box}body{margin:0;min-height:100vh;padding:24px 16px;background:#16110b;color:#f4ebdd;font:16px/1.55 system-ui,sans-serif}
main{max-width:720px;margin:0 auto;padding:28px 24px;border:1px solid #f4ebdd26;border-radius:22px;background:#241b11}
h1{margin:0 0 14px;font-size:1.6rem;line-height:1.25;overflow-wrap:anywhere}.d{margin:0 0 22px;white-space:pre-wrap;overflow-wrap:anywhere}
dl{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:14px;margin:0}dt{font-size:.82rem;color:#f4ebddb0}dd{margin:2px 0 0;font-weight:600;overflow-wrap:anywhere}
ul{display:grid;grid-template-columns:repeat(auto-fill,minmax(150px,1fr));gap:12px;margin:24px 0 0;padding:0;list-style:none}
.t{display:block;width:100%;aspect-ratio:1;padding:0;border:1px solid #f4ebdd33;border-radius:14px;overflow:hidden;background:#0003;cursor:zoom-in}.t img{display:block;width:100%;height:100%;object-fit:cover}
button:focus-visible{outline:2px solid #ef9d25;outline-offset:2px}
[popover]{position:fixed;inset:0;width:100vw;height:100vh;height:100dvh;max-width:none;max-height:none;margin:0;padding:0;border:0;background:#0a0704}
[popover] img{display:block;width:100%;height:100%;object-fit:contain}
@supports not selector(:popover-open){[popover]{display:none}}
.x{position:absolute;top:14px;right:14px;width:44px;height:44px;border:0;border-radius:50%;background:#f4ebdd;color:#16110b;font-size:1.5rem;line-height:1;cursor:pointer}
footer{margin:18px auto 0;text-align:center;font-size:.82rem;color:#f4ebdd99}`

function page(res: Response, status: number, title: string, body: string) {
  res.status(status)
  res.setHeader('Content-Security-Policy', "default-src 'none'; img-src 'self'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
  res.type('html').send(`<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex,nofollow,noarchive"><meta name="theme-color" content="#16110b"><meta property="og:title" content="${esc(title)}"><meta property="og:site_name" content="HAYAI"><title>${esc(title)}</title><style>${CSS}</style></head><body>${body}<footer>HAYAI · Solo lectura</footer></body></html>`)
}

compartidoRouter.use((_req, res, next) => {
  res.setHeader('X-Robots-Tag', 'noindex, nofollow, noarchive')
  res.setHeader('Cache-Control', 'no-store') // revocar corta el acceso al momento
  next()
})

compartidoRouter.get('/:token', async (req, res) => {
  const k = await sharedCard(req.params.token)
  if (!k) return page(res, 404, 'Enlace no disponible', '<main><h1>Enlace no disponible</h1><p class="d">Esta tarjeta ya no se comparte o el enlace está incompleto.</p></main>')
  const row = (label: string, v: string | null) => (v ? `<div><dt>${label}</dt><dd>${esc(v)}</dd></div>` : '')
  const src = (imageId: string) => `/compartido/${k.token}/imagenes/${imageId}`
  page(
    res,
    200,
    k.title,
    `<main><h1>${esc(k.title)}</h1>${k.description ? `<p class="d">${esc(k.description)}</p>` : ''}<dl>${row('Estado', k.column)}${row('Prioridad', PRIORITY[k.priority])}${row('Responsable', k.assignee)}${row('Fecha límite', k.dueDate && date(k.dueDate))}${row('Cliente', k.client)}</dl>${
      k.images.length
        ? `<ul>${k.images.map((im, i) => `<li><button class="t" popovertarget="i${i}" aria-label="Ver imagen ${i + 1} en pantalla completa"><img src="${src(im)}" alt="Imagen ${i + 1}"></button><div id="i${i}" popover><img src="${src(im)}" alt="Imagen ${i + 1}" loading="lazy"><button class="x" popovertarget="i${i}" popovertargetaction="hide" aria-label="Cerrar">×</button></div></li>`).join('')}</ul>`
        : ''
    }</main>`,
  )
})

compartidoRouter.get('/:token/imagenes/:id', async (req, res) => {
  const imageId = id.safeParse(req.params.id)
  const f = imageId.success ? await sharedImage(req.params.token, imageId.data) : null
  if (!f) throw new HttpError(404, 'Imagen no encontrada')
  res.setHeader('Content-Type', f.mime)
  res.setHeader('Content-Security-Policy', "default-src 'none'; sandbox")
  res.send(f.data)
})
