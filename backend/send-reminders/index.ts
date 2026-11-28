// Supabase Edge Function: بتبعت إيميل تذكير قبل كل مناسبة.
// بتشتغل مرة كل يوم (شوف SETUP.md). الأسرار بتتحط في Supabase، مش في الكود.
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const db = createClient(
  Deno.env.get("SUPABASE_URL")!,
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, // متاح تلقائيًا جوه الـ function
);
const RESEND_API_KEY = Deno.env.get("RESEND_API_KEY")!;
const FROM_EMAIL = Deno.env.get("FROM_EMAIL")!; // مثال: Gift Tech <hello@yourdomain.com>
const SITE_URL = Deno.env.get("SITE_URL") ?? "";

const TYPES: Record<string, string> = {
  bd: "عيد ميلاد", an: "ذكرى خطوبة أو زواج", val: "عيد الحب",
  grad: "تخرج أو نجاح", hol: "عيد أو مناسبة", other: "مناسبة",
};
const iso = (d: Date) => {
  const z = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${z(d.getMonth() + 1)}-${z(d.getDate())}`;
};
const esc = (s: unknown) =>
  String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]!));
const lastDay = (y: number, m: number) => new Date(y, m, 0).getDate(); // m من 1 لـ 12

Deno.serve(async () => {
  // تاريخ النهارده بتوقيت القاهرة
  const today = new Date(new Date().toLocaleString("en-US", { timeZone: "Africa/Cairo" }));
  today.setHours(0, 0, 0, 0);

  const { data: rows, error } = await db
    .from("occasions")
    .select("id, person_name, occasion_type, occasion_date, repeats, remind_days_before, is_auto, last_reminded_for, user_id");
  if (error) return new Response(error.message, { status: 500 });

  // البروفايلات في query منفصلة (مفيش foreign key مباشر بين occasions و profiles)
  const ids = [...new Set((rows ?? []).map((r) => r.user_id))];
  const { data: profs } = ids.length
    ? await db.from("profiles").select("id, email, full_name, remind_via").in("id", ids)
    : { data: [] };
  const byId = new Map((profs ?? []).map((x: any) => [x.id, x]));

  let sent = 0;
  for (const o of rows ?? []) {
    const p: any = byId.get(o.user_id);
    if (!p?.email) continue;
    // ملحوظة: SMS وواتساب لسه مش مربوطين بمزوّد. اللي اختارهم بيوصله إيميل بدلهم.

    const [y, m, d] = o.occasion_date.split("-").map(Number);
    let next = new Date(y, m - 1, d);
    if (o.repeats) {
      // 29 فبراير في السنين العادية بتتحسب 28 فبراير
      const at = (yr: number) => new Date(yr, m - 1, Math.min(d, lastDay(yr, m)));
      next = at(today.getFullYear());
      if (next < today) next = at(today.getFullYear() + 1);
    }
    const days = Math.round((next.getTime() - today.getTime()) / 864e5);
    if (days !== o.remind_days_before) continue;
    if (o.last_reminded_for === iso(next)) continue; // اتبعت قبل كده

    const who = o.is_auto ? "شريك حياتك" : (o.person_name ?? "");
    const what = TYPES[o.occasion_type] ?? "مناسبة";
    const when = days === 0 ? "النهارده" : days === 1 ? "بكره" : `بعد ${days} يوم`;

    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${RESEND_API_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: FROM_EMAIL,
        to: p.email,
        subject: `تذكير: ${what} ${who} ${when}`,
        html: `<div dir="rtl" style="font-family:Tahoma,sans-serif">
          <p>أهلًا ${esc(p.full_name?.split(" ")[0] ?? "")}،</p>
          <p>${what} <b>${esc(who)}</b> ${when}. لسه فيه وقت تختار هدية تليق بيه.</p>
          ${SITE_URL ? `<p><a href="${esc(SITE_URL)}">اختار الهدية من Gift Tech</a></p>` : ""}
          <p>تهادوا تحابوا</p></div>`,
      }),
    });
    if (res.ok) {
      await db.from("occasions").update({ last_reminded_for: iso(next) }).eq("id", o.id);
      sent++;
    }
  }
  return new Response(JSON.stringify({ sent }), { headers: { "Content-Type": "application/json" } });
});
