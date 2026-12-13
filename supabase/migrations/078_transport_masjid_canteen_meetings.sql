-- ═══════════════════════════════════════════════════════════════════
-- 078_transport_masjid_canteen_meetings.sql — Phase 15d:
-- transport (نقل) + masjid (مسجد) + canteen (کینٹین) +
-- meetings (اجلاس) + alumni (فارغ التحصیل)
--
-- STUDY VERDICT:
--   * Transport had NO tables — only an honest
--     UnavailableTransportRepository (vehicle/driver/route/stop
--     contract) + transport.view code. transport.manage already
--     exists server-side (005/019, labelled) but was missing from
--     the client catalog; the client mirror adds it here. New
--     tables, direct-Supabase write path (067/073/076 pattern),
--     RLS-enforced; editing requires connectivity, stated in UI.
--   * Transport fee: public.fees is ONE row per student per month
--     (ux_fees_live, 042) with no fee_type column, so a separate
--     transport fee row is structurally impossible. The clean
--     path is an atomic RPC that adds the route's monthly fee
--     into that month's amount_due (creating the row when
--     absent), guarded by transport_fee_charges
--     UNIQUE(tenant, student, month) so re-running the action
--     can never double-charge. Dues/installments read the same
--     amount_due/amount_paid, so nothing double-counts (14c/15c
--     lesson). Requires transport.manage + fees.create (the
--     codes that describe creating fee dues), checked up front.
--   * Canteen money: income.source_type CHECK (014, widened 070)
--     has no canteen fund; posting sales into income would need
--     inventing one (same deferral as library fines, 076).
--     Sales are recorded rows with a daily total; finance
--     posting is DEFERRED, never faked.
--   * Canteen stock: sale + stock decrement must be atomic, so
--     recording a sale is an RPC (canteen_record_sale): guarded
--     UPDATE ... WHERE stock >= qty, then the sale row with the
--     price snapshot. Overselling is structurally impossible.
--   * Alumni: students.status already carries 'graduated' (052).
--     Alumni extras (year, darja completed, occupation, contact)
--     live in alumni_profiles keyed by student — NOT new columns
--     on students, which rides the sync envelope and would ship
--     alumni fields to every device/parent read. RLS reuses
--     students.view (read) / students.update (write).
--   * Masjid prayer times are tenant reference data: guardian
--     read (parent sees jamaat times), masjid.manage writes.
--     No seed rows — times are the madrasa's own; the UI shows
--     the five prayers empty until set, never invented times.
--
-- Codes: transport.view/manage exist (005/019). New:
-- masjid.view/manage, canteen.view/manage, meetings.view/manage.
-- Grants:
--   * all eight: tenant_owner, tenant_admin, mohtamim,
--     naib_mohtamim (all-tenant-codes tier, explicit like 076).
--   * transport.view+manage: nazim_aala, nazim_intizamia;
--     transport.view also daftar_dar.
--   * masjid.view: nazim_aala, nazim_intizamia, nazim_taleem,
--     nazim_darul_iqama, warden, ustad, ustad_hifz, teacher,
--     staff, daftar_dar. masjid.manage: nazim_aala,
--     nazim_intizamia.
--   * canteen.view+manage: store_incharge, nazim_maliyat,
--     nazim_aala; canteen.view also accountant.
--   * meetings.view: nazim_aala, nazim_taleem, nazim_intizamia,
--     nazim_maliyat, hr_incharge. meetings.manage: nazim_aala,
--     nazim_intizamia.
-- Existing tenants via 054 per-tenant backfill; new tenants via
-- provision_role_templates (021).
--
-- RLS:
--   * transport routes SELECT: transport.view OR guardian of any
--     student (route name for the parent view); writes manage.
--   * transport_students SELECT: transport.view OR guardian of
--     the student; writes manage. One ACTIVE route per student
--     (partial unique); route capacity via trigger (076 pattern).
--   * transport_fee_charges SELECT: transport.view OR fees.view;
--     no direct writes — the RPC is the only write path.
--   * masjid_prayer_times SELECT: masjid.view OR guardian of any
--     student; writes manage. duties/khutbah: view/manage.
--   * canteen items/sales SELECT: canteen.view; items writes
--     manage; sales no direct INSERT (RPC only), UPDATE/DELETE
--     manage (correcting mistakes; stock is NOT auto-restored —
--     stated in UI, adjust item stock manually).
--   * meetings view/manage. alumni_profiles students.view/update.
-- Tenant identity from trusted auth context; function grants
-- untouched (065/066 posture preserved).
--
-- Idempotent: CREATE TABLE/INDEX IF NOT EXISTS, ADD COLUMN IF
-- NOT EXISTS, DROP POLICY/TRIGGER IF EXISTS + CREATE,
-- ON CONFLICT DO NOTHING throughout.
-- ═══════════════════════════════════════════════════════════════════

-- ── transport tables ─────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.transport_routes (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name         TEXT NOT NULL CHECK (char_length(btrim(name)) > 0),
  vehicle_no   TEXT,
  driver_name  TEXT,
  driver_phone TEXT,
  capacity     INT NOT NULL DEFAULT 0 CHECK (capacity >= 0),
  monthly_fee  NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (monthly_fee >= 0),
  notes        TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT transport_routes_id_tenant_unique UNIQUE (id, tenant_id)
);

CREATE TABLE IF NOT EXISTS public.transport_students (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  route_id    UUID NOT NULL,
  student_id  UUID NOT NULL,
  stop_name   TEXT,
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT transport_students_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT transport_students_route_fk
    FOREIGN KEY (route_id, tenant_id)
    REFERENCES public.transport_routes(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT transport_students_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE RESTRICT
);

-- One active route per student.
CREATE UNIQUE INDEX IF NOT EXISTS ux_transport_student_active
  ON public.transport_students (tenant_id, student_id)
  WHERE is_active;

-- Fee-charge ledger: the double-charge guard for the RPC below.
CREATE TABLE IF NOT EXISTS public.transport_fee_charges (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id  UUID NOT NULL,
  route_id    UUID NOT NULL,
  month       TEXT NOT NULL CHECK (month ~ '^[0-9]{4}-[0-9]{2}$'),
  amount      NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
  created_by  UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT transport_fee_charges_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT transport_fee_charges_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT transport_fee_charges_route_fk
    FOREIGN KEY (route_id, tenant_id)
    REFERENCES public.transport_routes(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT transport_fee_charges_unique
    UNIQUE (tenant_id, student_id, month)
);

-- Capacity guard: active riders on a route <= capacity (076 pattern).
CREATE OR REPLACE FUNCTION public.transport_capacity_guard()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_capacity INT;
  v_active   INT;
BEGIN
  IF NOT NEW.is_active THEN
    RETURN NEW;
  END IF;
  SELECT capacity INTO v_capacity
    FROM public.transport_routes
   WHERE id = NEW.route_id AND tenant_id = NEW.tenant_id;
  IF v_capacity IS NULL OR v_capacity = 0 THEN
    RETURN NEW; -- FK rejects unknown route; 0 = capacity unset
  END IF;
  SELECT count(*) INTO v_active
    FROM public.transport_students
   WHERE route_id = NEW.route_id
     AND tenant_id = NEW.tenant_id
     AND is_active
     AND id <> NEW.id;
  IF v_active >= v_capacity THEN
    RAISE EXCEPTION 'transport route is full (capacity %)', v_capacity
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS transport_students_capacity
  ON public.transport_students;
CREATE TRIGGER transport_students_capacity
  BEFORE INSERT OR UPDATE ON public.transport_students
  FOR EACH ROW EXECUTE FUNCTION public.transport_capacity_guard();

-- ── masjid tables ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.masjid_prayer_times (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  prayer       TEXT NOT NULL
               CHECK (prayer IN ('fajr','dhuhr','asr','maghrib','isha','jumuah')),
  adhan_time   TIME,
  jamaat_time  TIME,
  note         TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT masjid_prayer_times_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT masjid_prayer_times_unique UNIQUE (tenant_id, prayer)
);

CREATE TABLE IF NOT EXISTS public.masjid_duties (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  duty_date   DATE NOT NULL,
  role        TEXT NOT NULL CHECK (role IN ('imam','muezzin','khadim')),
  person_name TEXT NOT NULL CHECK (char_length(btrim(person_name)) > 0),
  prayer      TEXT
              CHECK (prayer IS NULL OR prayer IN
                ('fajr','dhuhr','asr','maghrib','isha','jumuah')),
  notes       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT masjid_duties_id_tenant_unique UNIQUE (id, tenant_id)
);
CREATE INDEX IF NOT EXISTS idx_masjid_duties_date
  ON public.masjid_duties (tenant_id, duty_date);

CREATE TABLE IF NOT EXISTS public.masjid_khutbah (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  khutbah_date DATE NOT NULL,
  khateeb     TEXT NOT NULL CHECK (char_length(btrim(khateeb)) > 0),
  topic       TEXT,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT masjid_khutbah_id_tenant_unique UNIQUE (id, tenant_id)
);
CREATE INDEX IF NOT EXISTS idx_masjid_khutbah_date
  ON public.masjid_khutbah (tenant_id, khutbah_date);

-- ── canteen tables ───────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.canteen_items (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  name        TEXT NOT NULL CHECK (char_length(btrim(name)) > 0),
  price       NUMERIC(12,2) NOT NULL DEFAULT 0 CHECK (price >= 0),
  stock       INT NOT NULL DEFAULT 0 CHECK (stock >= 0),
  is_active   BOOLEAN NOT NULL DEFAULT TRUE,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT canteen_items_id_tenant_unique UNIQUE (id, tenant_id)
);

CREATE TABLE IF NOT EXISTS public.canteen_sales (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id     UUID NOT NULL,
  student_id  UUID,
  qty         INT NOT NULL CHECK (qty > 0),
  unit_price  NUMERIC(12,2) NOT NULL CHECK (unit_price >= 0),
  amount      NUMERIC(12,2) NOT NULL CHECK (amount >= 0),
  sold_on     DATE NOT NULL DEFAULT CURRENT_DATE,
  recorded_by UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT canteen_sales_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT canteen_sales_item_fk
    FOREIGN KEY (item_id, tenant_id)
    REFERENCES public.canteen_items(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT canteen_sales_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE SET NULL (student_id)
);
CREATE INDEX IF NOT EXISTS idx_canteen_sales_date
  ON public.canteen_sales (tenant_id, sold_on);

-- ── meetings ─────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.meetings (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  title       TEXT NOT NULL CHECK (char_length(btrim(title)) > 0),
  meeting_at  TIMESTAMPTZ NOT NULL,
  attendees   TEXT,
  agenda      TEXT,
  decisions   TEXT,
  created_by  UUID,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT meetings_id_tenant_unique UNIQUE (id, tenant_id)
);
CREATE INDEX IF NOT EXISTS idx_meetings_at
  ON public.meetings (tenant_id, meeting_at DESC);

-- ── alumni profiles ──────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.alumni_profiles (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  student_id       UUID NOT NULL,
  graduation_year  INT CHECK (graduation_year IS NULL
                              OR graduation_year BETWEEN 1950 AND 2100),
  darja_completed  TEXT,
  occupation       TEXT,
  contact_phone    TEXT,
  notes            TEXT,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
  CONSTRAINT alumni_profiles_id_tenant_unique UNIQUE (id, tenant_id),
  CONSTRAINT alumni_profiles_student_fk
    FOREIGN KEY (student_id, tenant_id)
    REFERENCES public.students(id, tenant_id) ON DELETE RESTRICT,
  CONSTRAINT alumni_profiles_unique UNIQUE (tenant_id, student_id)
);

-- updated_at triggers
DROP TRIGGER IF EXISTS transport_routes_set_updated_at
  ON public.transport_routes;
CREATE TRIGGER transport_routes_set_updated_at
  BEFORE UPDATE ON public.transport_routes
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS transport_students_set_updated_at
  ON public.transport_students;
CREATE TRIGGER transport_students_set_updated_at
  BEFORE UPDATE ON public.transport_students
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS masjid_prayer_times_set_updated_at
  ON public.masjid_prayer_times;
CREATE TRIGGER masjid_prayer_times_set_updated_at
  BEFORE UPDATE ON public.masjid_prayer_times
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS masjid_duties_set_updated_at
  ON public.masjid_duties;
CREATE TRIGGER masjid_duties_set_updated_at
  BEFORE UPDATE ON public.masjid_duties
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS masjid_khutbah_set_updated_at
  ON public.masjid_khutbah;
CREATE TRIGGER masjid_khutbah_set_updated_at
  BEFORE UPDATE ON public.masjid_khutbah
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS canteen_items_set_updated_at
  ON public.canteen_items;
CREATE TRIGGER canteen_items_set_updated_at
  BEFORE UPDATE ON public.canteen_items
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS meetings_set_updated_at ON public.meetings;
CREATE TRIGGER meetings_set_updated_at
  BEFORE UPDATE ON public.meetings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS alumni_profiles_set_updated_at
  ON public.alumni_profiles;
CREATE TRIGGER alumni_profiles_set_updated_at
  BEFORE UPDATE ON public.alumni_profiles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ── permission codes ─────────────────────────────────────────────
INSERT INTO public.permissions
  (code, name, module, description, label_urdu, category_urdu, sort_order)
VALUES
  ('masjid.view', 'View Masjid', 'masjid',
   'Read prayer times, duty roster and khutbah schedule',
   'مسجد کے اوقات و انتظام دیکھنا', 'مسجد', 1),
  ('masjid.manage', 'Manage Masjid', 'masjid',
   'Edit prayer times, duty roster and khutbah schedule',
   'مسجد کا انتظام کرنا', 'مسجد', 2),
  ('canteen.view', 'View Canteen', 'canteen',
   'Read canteen items, stock and sales',
   'کینٹین دیکھنا', 'کینٹین', 1),
  ('canteen.manage', 'Manage Canteen', 'canteen',
   'Manage canteen items, stock and sales',
   'کینٹین کا انتظام کرنا', 'کینٹین', 2),
  ('meetings.view', 'View Meetings', 'meetings',
   'Read the meetings log',
   'اجلاس دیکھنا', 'اجلاس', 1),
  ('meetings.manage', 'Manage Meetings', 'meetings',
   'Record and edit meetings and decisions',
   'اجلاس درج کرنا', 'اجلاس', 2)
ON CONFLICT (code) DO NOTHING;

UPDATE public.permissions SET label_urdu = 'مسجد کے اوقات و انتظام دیکھنا',
  category_urdu = 'مسجد', sort_order = 1 WHERE code = 'masjid.view';
UPDATE public.permissions SET label_urdu = 'مسجد کا انتظام کرنا',
  category_urdu = 'مسجد', sort_order = 2 WHERE code = 'masjid.manage';
UPDATE public.permissions SET label_urdu = 'کینٹین دیکھنا',
  category_urdu = 'کینٹین', sort_order = 1 WHERE code = 'canteen.view';
UPDATE public.permissions SET label_urdu = 'کینٹین کا انتظام کرنا',
  category_urdu = 'کینٹین', sort_order = 2 WHERE code = 'canteen.manage';
UPDATE public.permissions SET label_urdu = 'اجلاس دیکھنا',
  category_urdu = 'اجلاس', sort_order = 1 WHERE code = 'meetings.view';
UPDATE public.permissions SET label_urdu = 'اجلاس درج کرنا',
  category_urdu = 'اجلاس', sort_order = 2 WHERE code = 'meetings.manage';
-- transport codes exist since 005/019; keep their labels pinned.
UPDATE public.permissions SET label_urdu = 'ٹرانسپورٹ دیکھنا',
  category_urdu = 'ٹرانسپورٹ', sort_order = 1 WHERE code = 'transport.view';
UPDATE public.permissions SET label_urdu = 'ٹرانسپورٹ کا انتظام کرنا',
  category_urdu = 'ٹرانسپورٹ', sort_order = 2 WHERE code = 'transport.manage';

-- ── global grants ────────────────────────────────────────────────
INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE r.name IN ('tenant_owner', 'tenant_admin', 'mohtamim',
                  'naib_mohtamim')
   AND p.code IN ('transport.view', 'transport.manage',
                  'masjid.view', 'masjid.manage',
                  'canteen.view', 'canteen.manage',
                  'meetings.view', 'meetings.manage')
ON CONFLICT (role_id, permission_id) DO NOTHING;

INSERT INTO public.role_permissions (role_id, permission_id)
SELECT r.id, p.id
  FROM public.roles r
 CROSS JOIN public.permissions p
 WHERE (r.name IN ('nazim_aala', 'nazim_intizamia')
        AND p.code IN ('transport.view', 'transport.manage',
                       'masjid.view', 'masjid.manage',
                       'meetings.view', 'meetings.manage'))
    OR (r.name = 'daftar_dar'
        AND p.code IN ('transport.view', 'masjid.view'))
    OR (r.name IN ('nazim_taleem', 'nazim_darul_iqama', 'warden',
                   'ustad', 'ustad_hifz', 'teacher', 'staff')
        AND p.code = 'masjid.view')
    OR (r.name IN ('store_incharge', 'nazim_maliyat', 'nazim_aala')
        AND p.code IN ('canteen.view', 'canteen.manage'))
    OR (r.name = 'accountant' AND p.code = 'canteen.view')
    OR (r.name IN ('nazim_taleem', 'nazim_maliyat', 'hr_incharge')
        AND p.code = 'meetings.view')
ON CONFLICT (role_id, permission_id) DO NOTHING;

-- ── per-tenant backfill (054 pattern) ────────────────────────────
INSERT INTO public.tenant_role_permissions (tenant_role_id, permission_id)
SELECT tr.id, p.id
  FROM public.tenant_roles tr
  JOIN public.roles r             ON r.name = tr.template_key
  JOIN public.role_permissions rp ON rp.role_id = r.id
  JOIN public.permissions p       ON p.id = rp.permission_id
 WHERE p.code IN ('transport.view', 'transport.manage',
                  'masjid.view', 'masjid.manage',
                  'canteen.view', 'canteen.manage',
                  'meetings.view', 'meetings.manage')
ON CONFLICT (tenant_role_id, permission_id) DO NOTHING;

-- ── RPC: add this month's transport fee to fee dues ──────────────
-- Atomic + idempotent: transport_fee_charges UNIQUE blocks any
-- second charge for the same student+month; the amount lands in
-- fees.amount_due for that month (row created when absent).
CREATE OR REPLACE FUNCTION public.transport_charge_monthly_fee(
  p_tenant_id UUID,
  p_month     TEXT
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rider   RECORD;
  v_charged INT := 0;
  v_skipped INT := 0;
  v_total   NUMERIC(12,2) := 0;
  v_due     DATE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'transport_charge: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'transport_charge: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'transport.manage') THEN
    RAISE EXCEPTION 'transport_charge: missing transport.manage permission';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'fees.create') THEN
    RAISE EXCEPTION 'transport_charge: missing fees.create permission';
  END IF;
  IF p_month IS NULL OR p_month !~ '^[0-9]{4}-[0-9]{2}$' THEN
    RAISE EXCEPTION 'transport_charge: month must be YYYY-MM';
  END IF;
  v_due := (p_month || '-10')::date;

  FOR v_rider IN
    SELECT ts.student_id, ts.route_id, r.monthly_fee
      FROM public.transport_students ts
      JOIN public.transport_routes r
        ON r.id = ts.route_id AND r.tenant_id = ts.tenant_id
     WHERE ts.tenant_id = p_tenant_id
       AND ts.is_active
       AND r.monthly_fee > 0
  LOOP
    INSERT INTO public.transport_fee_charges
      (tenant_id, student_id, route_id, month, amount, created_by)
    VALUES (p_tenant_id, v_rider.student_id, v_rider.route_id,
            p_month, v_rider.monthly_fee, auth.uid())
    ON CONFLICT (tenant_id, student_id, month) DO NOTHING;
    IF NOT FOUND THEN
      v_skipped := v_skipped + 1;
      CONTINUE;
    END IF;

    UPDATE public.fees
       SET amount_due = amount_due + v_rider.monthly_fee,
           updated_at = now()
     WHERE tenant_id = p_tenant_id
       AND student_id = v_rider.student_id
       AND month = p_month
       AND deleted_at IS NULL;
    IF NOT FOUND THEN
      INSERT INTO public.fees
        (id, tenant_id, student_id, month, amount_due, amount_paid,
         due_date)
      VALUES (gen_random_uuid(), p_tenant_id, v_rider.student_id,
              p_month, v_rider.monthly_fee, 0, v_due);
    END IF;
    v_charged := v_charged + 1;
    v_total := v_total + v_rider.monthly_fee;
  END LOOP;

  RETURN jsonb_build_object(
    'charged', v_charged, 'skipped', v_skipped, 'total', v_total);
END;
$$;

-- ── RPC: record a canteen sale (atomic stock decrement) ──────────
CREATE OR REPLACE FUNCTION public.canteen_record_sale(
  p_tenant_id  UUID,
  p_item_id    UUID,
  p_qty        INT,
  p_student_id UUID DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_price NUMERIC(12,2);
  v_sale  UUID;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'canteen_sale: not authenticated';
  END IF;
  IF NOT public.is_tenant_member(p_tenant_id) THEN
    RAISE EXCEPTION 'canteen_sale: not an active member of tenant';
  END IF;
  IF NOT public.tenant_has_permission(p_tenant_id, 'canteen.manage') THEN
    RAISE EXCEPTION 'canteen_sale: missing canteen.manage permission';
  END IF;
  IF p_qty IS NULL OR p_qty <= 0 THEN
    RAISE EXCEPTION 'canteen_sale: qty must be positive';
  END IF;

  UPDATE public.canteen_items
     SET stock = stock - p_qty, updated_at = now()
   WHERE id = p_item_id AND tenant_id = p_tenant_id
     AND is_active AND stock >= p_qty
  RETURNING price INTO v_price;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'canteen_sale: item unavailable or stock insufficient';
  END IF;

  INSERT INTO public.canteen_sales
    (tenant_id, item_id, student_id, qty, unit_price, amount,
     recorded_by)
  VALUES (p_tenant_id, p_item_id, p_student_id, p_qty, v_price,
          v_price * p_qty, auth.uid())
  RETURNING id INTO v_sale;

  RETURN jsonb_build_object(
    'sale_id', v_sale, 'amount', v_price * p_qty);
END;
$$;

-- ── RLS ──────────────────────────────────────────────────────────
ALTER TABLE public.transport_routes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transport_students ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transport_fee_charges ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masjid_prayer_times ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masjid_duties ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.masjid_khutbah ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.canteen_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.canteen_sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.meetings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.alumni_profiles ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.transport_routes FROM PUBLIC, anon;
REVOKE ALL ON public.transport_students FROM PUBLIC, anon;
REVOKE ALL ON public.transport_fee_charges FROM PUBLIC, anon;
REVOKE ALL ON public.masjid_prayer_times FROM PUBLIC, anon;
REVOKE ALL ON public.masjid_duties FROM PUBLIC, anon;
REVOKE ALL ON public.masjid_khutbah FROM PUBLIC, anon;
REVOKE ALL ON public.canteen_items FROM PUBLIC, anon;
REVOKE ALL ON public.canteen_sales FROM PUBLIC, anon;
REVOKE ALL ON public.meetings FROM PUBLIC, anon;
REVOKE ALL ON public.alumni_profiles FROM PUBLIC, anon;

GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.transport_routes TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.transport_students TO authenticated;
GRANT SELECT ON public.transport_fee_charges TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.masjid_prayer_times TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.masjid_duties TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.masjid_khutbah TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.canteen_items TO authenticated;
GRANT SELECT, UPDATE, DELETE ON public.canteen_sales TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.meetings TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.alumni_profiles TO authenticated;

-- transport routes: view or guardian-of-any read; manage writes.
DROP POLICY IF EXISTS transport_routes_select_tenant
  ON public.transport_routes;
CREATE POLICY transport_routes_select_tenant
  ON public.transport_routes FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_routes.tenant_id)
        AND (public.tenant_has_permission(
               transport_routes.tenant_id, 'transport.view')
             OR EXISTS (
               SELECT 1 FROM public.students s
               WHERE s.tenant_id = transport_routes.tenant_id
                 AND public.is_guardian_of(
                   transport_routes.tenant_id, s.id))))
  );
DROP POLICY IF EXISTS transport_routes_insert_tenant
  ON public.transport_routes;
CREATE POLICY transport_routes_insert_tenant
  ON public.transport_routes FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_routes.tenant_id)
        AND public.tenant_has_permission(
          transport_routes.tenant_id, 'transport.manage'))
  );
DROP POLICY IF EXISTS transport_routes_update_tenant
  ON public.transport_routes;
CREATE POLICY transport_routes_update_tenant
  ON public.transport_routes FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_routes.tenant_id)
        AND public.tenant_has_permission(
          transport_routes.tenant_id, 'transport.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_routes.tenant_id)
        AND public.tenant_has_permission(
          transport_routes.tenant_id, 'transport.manage'))
  );
DROP POLICY IF EXISTS transport_routes_delete_tenant
  ON public.transport_routes;
CREATE POLICY transport_routes_delete_tenant
  ON public.transport_routes FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_routes.tenant_id)
        AND public.tenant_has_permission(
          transport_routes.tenant_id, 'transport.manage'))
  );

-- transport students: view or guardian-of-student read; manage writes.
DROP POLICY IF EXISTS transport_students_select_tenant
  ON public.transport_students;
CREATE POLICY transport_students_select_tenant
  ON public.transport_students FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_students.tenant_id)
        AND (public.tenant_has_permission(
               transport_students.tenant_id, 'transport.view')
             OR public.is_guardian_of(
               transport_students.tenant_id,
               transport_students.student_id)))
  );
DROP POLICY IF EXISTS transport_students_insert_tenant
  ON public.transport_students;
CREATE POLICY transport_students_insert_tenant
  ON public.transport_students FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_students.tenant_id)
        AND public.tenant_has_permission(
          transport_students.tenant_id, 'transport.manage'))
  );
DROP POLICY IF EXISTS transport_students_update_tenant
  ON public.transport_students;
CREATE POLICY transport_students_update_tenant
  ON public.transport_students FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_students.tenant_id)
        AND public.tenant_has_permission(
          transport_students.tenant_id, 'transport.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_students.tenant_id)
        AND public.tenant_has_permission(
          transport_students.tenant_id, 'transport.manage'))
  );
DROP POLICY IF EXISTS transport_students_delete_tenant
  ON public.transport_students;
CREATE POLICY transport_students_delete_tenant
  ON public.transport_students FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_students.tenant_id)
        AND public.tenant_has_permission(
          transport_students.tenant_id, 'transport.manage'))
  );

-- fee charges: read-only for transport/fees viewers; RPC writes.
DROP POLICY IF EXISTS transport_fee_charges_select_tenant
  ON public.transport_fee_charges;
CREATE POLICY transport_fee_charges_select_tenant
  ON public.transport_fee_charges FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(transport_fee_charges.tenant_id)
        AND (public.tenant_has_permission(
               transport_fee_charges.tenant_id, 'transport.view')
             OR public.tenant_has_permission(
               transport_fee_charges.tenant_id, 'fees.view')))
  );

-- masjid prayer times: view or guardian-of-any read; manage writes.
DROP POLICY IF EXISTS masjid_prayer_times_select_tenant
  ON public.masjid_prayer_times;
CREATE POLICY masjid_prayer_times_select_tenant
  ON public.masjid_prayer_times FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_prayer_times.tenant_id)
        AND (public.tenant_has_permission(
               masjid_prayer_times.tenant_id, 'masjid.view')
             OR EXISTS (
               SELECT 1 FROM public.students s
               WHERE s.tenant_id = masjid_prayer_times.tenant_id
                 AND public.is_guardian_of(
                   masjid_prayer_times.tenant_id, s.id))))
  );
DROP POLICY IF EXISTS masjid_prayer_times_insert_tenant
  ON public.masjid_prayer_times;
CREATE POLICY masjid_prayer_times_insert_tenant
  ON public.masjid_prayer_times FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_prayer_times.tenant_id)
        AND public.tenant_has_permission(
          masjid_prayer_times.tenant_id, 'masjid.manage'))
  );
DROP POLICY IF EXISTS masjid_prayer_times_update_tenant
  ON public.masjid_prayer_times;
CREATE POLICY masjid_prayer_times_update_tenant
  ON public.masjid_prayer_times FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_prayer_times.tenant_id)
        AND public.tenant_has_permission(
          masjid_prayer_times.tenant_id, 'masjid.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_prayer_times.tenant_id)
        AND public.tenant_has_permission(
          masjid_prayer_times.tenant_id, 'masjid.manage'))
  );
DROP POLICY IF EXISTS masjid_prayer_times_delete_tenant
  ON public.masjid_prayer_times;
CREATE POLICY masjid_prayer_times_delete_tenant
  ON public.masjid_prayer_times FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_prayer_times.tenant_id)
        AND public.tenant_has_permission(
          masjid_prayer_times.tenant_id, 'masjid.manage'))
  );

-- masjid duties: view read; manage writes.
DROP POLICY IF EXISTS masjid_duties_select_tenant ON public.masjid_duties;
CREATE POLICY masjid_duties_select_tenant
  ON public.masjid_duties FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_duties.tenant_id)
        AND public.tenant_has_permission(
          masjid_duties.tenant_id, 'masjid.view'))
  );
DROP POLICY IF EXISTS masjid_duties_insert_tenant ON public.masjid_duties;
CREATE POLICY masjid_duties_insert_tenant
  ON public.masjid_duties FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_duties.tenant_id)
        AND public.tenant_has_permission(
          masjid_duties.tenant_id, 'masjid.manage'))
  );
DROP POLICY IF EXISTS masjid_duties_update_tenant ON public.masjid_duties;
CREATE POLICY masjid_duties_update_tenant
  ON public.masjid_duties FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_duties.tenant_id)
        AND public.tenant_has_permission(
          masjid_duties.tenant_id, 'masjid.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_duties.tenant_id)
        AND public.tenant_has_permission(
          masjid_duties.tenant_id, 'masjid.manage'))
  );
DROP POLICY IF EXISTS masjid_duties_delete_tenant ON public.masjid_duties;
CREATE POLICY masjid_duties_delete_tenant
  ON public.masjid_duties FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_duties.tenant_id)
        AND public.tenant_has_permission(
          masjid_duties.tenant_id, 'masjid.manage'))
  );

-- masjid khutbah: view read; manage writes.
DROP POLICY IF EXISTS masjid_khutbah_select_tenant ON public.masjid_khutbah;
CREATE POLICY masjid_khutbah_select_tenant
  ON public.masjid_khutbah FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_khutbah.tenant_id)
        AND public.tenant_has_permission(
          masjid_khutbah.tenant_id, 'masjid.view'))
  );
DROP POLICY IF EXISTS masjid_khutbah_insert_tenant ON public.masjid_khutbah;
CREATE POLICY masjid_khutbah_insert_tenant
  ON public.masjid_khutbah FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_khutbah.tenant_id)
        AND public.tenant_has_permission(
          masjid_khutbah.tenant_id, 'masjid.manage'))
  );
DROP POLICY IF EXISTS masjid_khutbah_update_tenant ON public.masjid_khutbah;
CREATE POLICY masjid_khutbah_update_tenant
  ON public.masjid_khutbah FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_khutbah.tenant_id)
        AND public.tenant_has_permission(
          masjid_khutbah.tenant_id, 'masjid.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_khutbah.tenant_id)
        AND public.tenant_has_permission(
          masjid_khutbah.tenant_id, 'masjid.manage'))
  );
DROP POLICY IF EXISTS masjid_khutbah_delete_tenant ON public.masjid_khutbah;
CREATE POLICY masjid_khutbah_delete_tenant
  ON public.masjid_khutbah FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(masjid_khutbah.tenant_id)
        AND public.tenant_has_permission(
          masjid_khutbah.tenant_id, 'masjid.manage'))
  );

-- canteen items: view read; manage writes.
DROP POLICY IF EXISTS canteen_items_select_tenant ON public.canteen_items;
CREATE POLICY canteen_items_select_tenant
  ON public.canteen_items FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_items.tenant_id)
        AND public.tenant_has_permission(
          canteen_items.tenant_id, 'canteen.view'))
  );
DROP POLICY IF EXISTS canteen_items_insert_tenant ON public.canteen_items;
CREATE POLICY canteen_items_insert_tenant
  ON public.canteen_items FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_items.tenant_id)
        AND public.tenant_has_permission(
          canteen_items.tenant_id, 'canteen.manage'))
  );
DROP POLICY IF EXISTS canteen_items_update_tenant ON public.canteen_items;
CREATE POLICY canteen_items_update_tenant
  ON public.canteen_items FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_items.tenant_id)
        AND public.tenant_has_permission(
          canteen_items.tenant_id, 'canteen.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_items.tenant_id)
        AND public.tenant_has_permission(
          canteen_items.tenant_id, 'canteen.manage'))
  );
DROP POLICY IF EXISTS canteen_items_delete_tenant ON public.canteen_items;
CREATE POLICY canteen_items_delete_tenant
  ON public.canteen_items FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_items.tenant_id)
        AND public.tenant_has_permission(
          canteen_items.tenant_id, 'canteen.manage'))
  );

-- canteen sales: view read; manage correct/delete; RPC inserts.
DROP POLICY IF EXISTS canteen_sales_select_tenant ON public.canteen_sales;
CREATE POLICY canteen_sales_select_tenant
  ON public.canteen_sales FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_sales.tenant_id)
        AND public.tenant_has_permission(
          canteen_sales.tenant_id, 'canteen.view'))
  );
DROP POLICY IF EXISTS canteen_sales_update_tenant ON public.canteen_sales;
CREATE POLICY canteen_sales_update_tenant
  ON public.canteen_sales FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_sales.tenant_id)
        AND public.tenant_has_permission(
          canteen_sales.tenant_id, 'canteen.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_sales.tenant_id)
        AND public.tenant_has_permission(
          canteen_sales.tenant_id, 'canteen.manage'))
  );
DROP POLICY IF EXISTS canteen_sales_delete_tenant ON public.canteen_sales;
CREATE POLICY canteen_sales_delete_tenant
  ON public.canteen_sales FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(canteen_sales.tenant_id)
        AND public.tenant_has_permission(
          canteen_sales.tenant_id, 'canteen.manage'))
  );

-- meetings: view read; manage writes.
DROP POLICY IF EXISTS meetings_select_tenant ON public.meetings;
CREATE POLICY meetings_select_tenant
  ON public.meetings FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(meetings.tenant_id)
        AND public.tenant_has_permission(
          meetings.tenant_id, 'meetings.view'))
  );
DROP POLICY IF EXISTS meetings_insert_tenant ON public.meetings;
CREATE POLICY meetings_insert_tenant
  ON public.meetings FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(meetings.tenant_id)
        AND public.tenant_has_permission(
          meetings.tenant_id, 'meetings.manage'))
  );
DROP POLICY IF EXISTS meetings_update_tenant ON public.meetings;
CREATE POLICY meetings_update_tenant
  ON public.meetings FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(meetings.tenant_id)
        AND public.tenant_has_permission(
          meetings.tenant_id, 'meetings.manage'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(meetings.tenant_id)
        AND public.tenant_has_permission(
          meetings.tenant_id, 'meetings.manage'))
  );
DROP POLICY IF EXISTS meetings_delete_tenant ON public.meetings;
CREATE POLICY meetings_delete_tenant
  ON public.meetings FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(meetings.tenant_id)
        AND public.tenant_has_permission(
          meetings.tenant_id, 'meetings.manage'))
  );

-- alumni profiles: students.view read; students.update writes.
DROP POLICY IF EXISTS alumni_profiles_select_tenant
  ON public.alumni_profiles;
CREATE POLICY alumni_profiles_select_tenant
  ON public.alumni_profiles FOR SELECT USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(alumni_profiles.tenant_id)
        AND public.tenant_has_permission(
          alumni_profiles.tenant_id, 'students.view'))
  );
DROP POLICY IF EXISTS alumni_profiles_insert_tenant
  ON public.alumni_profiles;
CREATE POLICY alumni_profiles_insert_tenant
  ON public.alumni_profiles FOR INSERT WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(alumni_profiles.tenant_id)
        AND public.tenant_has_permission(
          alumni_profiles.tenant_id, 'students.update'))
  );
DROP POLICY IF EXISTS alumni_profiles_update_tenant
  ON public.alumni_profiles;
CREATE POLICY alumni_profiles_update_tenant
  ON public.alumni_profiles FOR UPDATE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(alumni_profiles.tenant_id)
        AND public.tenant_has_permission(
          alumni_profiles.tenant_id, 'students.update'))
  ) WITH CHECK (
    public.is_platform_admin()
    OR (public.is_tenant_member(alumni_profiles.tenant_id)
        AND public.tenant_has_permission(
          alumni_profiles.tenant_id, 'students.update'))
  );
DROP POLICY IF EXISTS alumni_profiles_delete_tenant
  ON public.alumni_profiles;
CREATE POLICY alumni_profiles_delete_tenant
  ON public.alumni_profiles FOR DELETE USING (
    public.is_platform_admin()
    OR (public.is_tenant_member(alumni_profiles.tenant_id)
        AND public.tenant_has_permission(
          alumni_profiles.tenant_id, 'students.update'))
  );

-- ── ledger ───────────────────────────────────────────────────────
INSERT INTO public.schema_migrations(version)
VALUES ('078_transport_masjid_canteen_meetings')
ON CONFLICT DO NOTHING;
