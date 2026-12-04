# Sidequest Backend Starter

قالب Node.js 24 وNext.js App Router وTypeScript مع عميل Supabase للاستخدام على الخادم.

## التشغيل محليًا

استخدم Node.js 24 وpnpm 11.25.0.

```sh
pnpm install --frozen-lockfile
pnpm dev
```

```sh
curl -i http://localhost:3000/api/health
```

يعيد المسار HTTP 200 و`{"status":"ok"}` للتحقق من أن التطبيق يستجيب. يعمل فحص التطبيق قبل إعداد Supabase.

## إعداد Supabase

انسخ `.env.example` إلى `.env.local`. اضبط `SUPABASE_URL` على رابط مشروع Supabase و`SUPABASE_SECRET_KEY` على المفتاح السري الخاص بالخادم. أعد تشغيل خادم التطوير بعد تغيير الإعدادات.

استورد `createSupabaseClient` من `@/lib/supabase/server` داخل Route Handlers أو أي كود يعمل على الخادم. المفتاح السري يتجاوز سياسات RLS، لذا استدعِ العميل فقط بعد التحقق من صلاحيات الطلب بحسب العملية. احتفظ بالمفتاح في متغير بيئة خاص بالخادم وتجنّب بادئة `NEXT_PUBLIC_`.

## التحقق والبناء

```sh
pnpm typecheck
pnpm lint
pnpm build
pnpm start
```

يتطلب `pnpm start` اكتمال بناء الإنتاج. راجع [هيكل المشروع](docs/structure.md) لمعرفة مكان إضافة المسارات والخدمات.
