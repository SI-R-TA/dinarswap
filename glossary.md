# Glossary — English ↔ Arabic

Use these Arabic terms everywhere in the Mini App and in bot messages. Style: clear Modern Standard Arabic, short sentences, addressing the user directly. Digits: Western digits (0–9) in prices and numbers unless the owner decides otherwise.

| English | Arabic | Notes |
|---|---|---|
| DinarSwap | DinarSwap | platform name, kept in Latin letters |
| offer | عرض | a buy or sell post |
| buy / sell | شراء / بيع | `side` 0 = buy, 1 = sell |
| store | متجر | the public profile that publishes offers |
| account number | رقم الحساب | 10 digits, private to the owner and staff (`users.account_no`) |
| store number | رقم المتجر | 10 digits, public: search and share links (`merchants.public_id`) |
| account type | نوع الحساب | |
| regular user | مستخدم عادي | |
| freelancer | عامل حر | works online |
| merchant | تاجر | |
| currency | عملة | |
| quote currency | عملة التسعير | the dinar |
| default currency | العملة الافتراضية | the euro; each user can pick a preferred one |
| price | السعر | |
| available amount | الكمية المتاحة | |
| minimum / maximum limit | الحد الأدنى / الحد الأقصى | per transaction |
| bank | بنك | |
| payment method | طريقة الدفع | |
| wilaya | ولاية | |
| contact links | روابط التواصل | locked after the first published offer |
| note | ملاحظة | terms of sale, contact hours |
| follow / unfollow | متابعة / إلغاء المتابعة | |
| active now | نشط الآن | presence, green |
| last seen | آخر ظهور | presence |
| reference price | السعر المرجعي | computed from the offers themselves |
| renew | تجديد | |
| expire / expired | انتهاء / منتهٍ | |
| pause | إيقاف مؤقت | |
| cancel / delete | إلغاء / حذف | |
| disclaimer | إخلاء المسؤولية | shown when an offer is opened |
| report | بلاغ | |
| support case | طلب دعم | reports, link-change requests, appeals |
| staff | فريق العمل | |
| admin | أدمن | |
| moderator | مشرف | |
| support | دعم | |
| invitation / accept / decline | دعوة / قبول / رفض | staff appointment |
| revoke membership | إلغاء العضوية | |
| restriction | تقييد | e.g. cannot publish |
| ban | حظر | |
| appeal | اعتراض | |
| verified phone | رقم موثّق | required before the first offer; no public badge |
| search by number | البحث برقم المتجر | |
| share | مشاركة | share link carries the store number |

## Message tone
- Errors: say what happened and what to do next in one sentence ("لا يمكن نشر أكثر من 3 عروض خلال 24 ساعة. جرّب لاحقاً.").
- Never show internal ids, `account_no`, phone numbers or raw error text to users.
