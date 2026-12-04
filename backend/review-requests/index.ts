// Edge Function: بعد 24 ساعة من التسليم بتبعت للعميل إيميل يقيّم الطلب + لينك التتبع.
// شغّلها مرة كل ساعة (Schedule). الأسرار: RESEND_API_KEY, FROM_EMAIL, SITE_URL
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const KEY = Deno.env.get("RESEND_API_KEY")!, FROM = Deno.env.get("FROM_EMAIL")!, SITE = Deno.env.get("SITE_URL") ?? "";
const esc = (s: unknown) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));

Deno.serve(async () => {
  const cutoff = new Date(Date.now() - 24 * 3600 * 1000).toISOString();
  const { data: orders, error } = await db.from("orders")
    .select("id, code, client_name, client_email, track_token")
    .eq("status", "delivered").is("review_sent_at", null).lte("delivered_at", cutoff).not("client_email", "is", null).limit(50);
  if (error) return new Response(error.message, { status: 500 });
  let sent = 0;
  for (const o of orders ?? []) {
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST", headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: FROM, to: o.client_email, subject: `إيه رأيك في طلبك ${o.code}؟`,
        html: `<div dir="rtl" style="font-family:Tahoma,sans-serif"><p>أهلاً ${esc(o.client_name)}،</p><p>نتمنى الهدية عجبتكم. قيّم طلبك من هنا، رأيك بيفرق معانا:</p><p><a href="${esc(SITE)}/#myo">قيّم الطلب ${esc(o.code)}</a></p></div>`,
      }),
    });
    if (r.ok) { await db.from("orders").update({ review_sent_at: new Date().toISOString() }).eq("id", o.id); sent++; }
  }
  return new Response(JSON.stringify({ sent }), { headers: { "Content-Type": "application/json" } });
});
