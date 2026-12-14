-- ═══════════════════════════════════════════════════════════════════
-- 092_demo_install_conflict_safe.sql — demo_install vs pre-existing
-- non-demo rows with demo-style keys.
--
-- Live failure (demo-madrassa tenant, 2026-12-14): demo_install
-- top-up died on invoices_tenant_id_invoice_number_key
-- (INV-DEMO-001). That tenant's demo-ish data carries is_demo=false
-- (demo_students=0, invoices=10 all non-demo), so the 091 core
-- guard re-ran the core inserts and collided on unique keys.
--
-- Fix: demo_install redefined (091 body) with a conflict-safe core
-- and module sections. Audit of every unique constraint/index the
-- seed can hit (staging pg_constraint + pg_indexes, 2026-12-14):
--   students      ux_students_roll_no (tenant, roll_no),
--                 ux_students_identity (tenant, name, father, class),
--                 students_roll_no_class_id_key
--   accounts      UNIQUE(tenant, code)
--   fee_structures UNIQUE(tenant, name, academic_year)
--   invoices      UNIQUE(tenant, invoice_number)
--   payments      UNIQUE(tenant, receipt_number)
--   income        UNIQUE(tenant, receipt_number)
--   donors        ux_donors_tenant_phone (tenant, phone)
--   fees          ux_fees_live (student, month)
--   fee_installment_plans ux_…_active_student (tenant, student)
--   fee_installments UNIQUE(plan, seq)
--   salary_payments ux_salary_posted_month (tenant, staff, month),
--                 ux_salary_payslip (tenant, payslip_number)
--   hostel_allocations active student / active bed partial uniques
--   hostel_roll_calls UNIQUE(tenant, room, student, date)
--   transport_students active-student partial unique
--   transport_fee_charges UNIQUE(tenant, student, month)
--   alumni_profiles UNIQUE(tenant, student)
--   certificate_issuances UNIQUE(serial) — global
--   custom_field_definitions ux_custom_fields_active_label
--                 (tenant, entity, label) WHERE is_active
--   attendance_timings active-name / one-default partial uniques
--   masjid_prayer_times UNIQUE(tenant, prayer)
--   academic_holidays UNIQUE(tenant, holiday_date)
--   tenant_calendar_settings PK(tenant)
--   + already-conflict-safe in 091: attendance, teacher_class_
--     assignments, student_guardians, results, hifz/namaz/tarbiyat
--     day uniques, student_hifz_progress PK, homework_completions,
--     timetable_entries cell/room/teacher uniques.
--   No unique key (duplicates impossible to collide): darjas,
--   classes, staff, fee_items, invoice_items, expenses,
--   announcements, exams, darja_sections, homework,
--   timetable_periods, library_books, book_issues, hostel_rooms,
--   transport_routes, masjid_duties/khutbah, canteen_items/sales,
--   meetings, notifications, discounts, scholarships, refunds.
--
-- Rules: existing demo rows are reused (partial core completes
-- instead of duplicating); a key held by a NON-demo row is never
-- taken over, re-flagged is_demo, or deleted — the demo row goes
-- in under a suffixed key (-2, -3, …) or the section row is
-- skipped via ON CONFLICT DO NOTHING where the user's row already
-- fills that slot. demo_remove/demo_status unchanged (still scoped
-- tenant_id + is_demo=true). Lockdown unchanged: service_role only.
-- ═══════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.demo_install(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_existing bigint;
  d1 uuid := gen_random_uuid(); d2 uuid := gen_random_uuid(); d3 uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid();
  c3 uuid := gen_random_uuid(); c4 uuid := gen_random_uuid();
  fs1 uuid := gen_random_uuid();
  fi1 uuid := gen_random_uuid(); fi2 uuid := gen_random_uuid(); fi3 uuid := gen_random_uuid();
  a_cash uuid := gen_random_uuid(); a_bank uuid := gen_random_uuid();
  s uuid;
  i int;
  student_ids uuid[] := '{}';
  v_names text[] := ARRAY['محمد احمد','علی رضا','حسن جاوید','عمر فاروق','بلال احمد','زید اکرم',
    'حمزہ شاہد','طلحہ محمود','عبداللہ نعیم','ابوبکر صدیق','عثمان غنی','سلمان راشد'];
  v_fathers text[] := ARRAY['محمد اسلم','عبدالرحیم','محمد شریف','غلام محمد','اللہ دتہ','محمد یوسف',
    'عبدالکریم','حاجی محمد دین','محمد اکرم','چوہدری انور علی','محمد صادق','عبدالغفار'];
  v_classes uuid[];
  v_darjas uuid[];
  staff_ids uuid[] := '{}';
  v_alum1 uuid; v_alum2 uuid;
  v_core boolean;
  v_found uuid;
  v_flag boolean;
  v_n int;
  v_key text;
  v_name text;
BEGIN

  -- 049: fail-closed — no demo operations for suspended/expired/cancelled tenants.
  PERFORM public.enforce_tenant_active(p_tenant_id);
  -- 091 top-up idempotency: core seed only when absent; every module
  -- section below guards on its own demo rows, so re-install over an
  -- older demo fills the new modules and never duplicates.
  SELECT count(*) INTO v_existing FROM public.students
   WHERE tenant_id = p_tenant_id AND is_demo = true
     AND roll_no LIKE 'DEMO-2026-%';
  -- 092: top-up reuse only when the WHOLE core is present; a partial
  -- core falls into the lookup-or-insert branch below, which reuses
  -- the demo rows that exist and fills the rest.
  v_core := v_existing >= 12
    AND (SELECT count(*) FROM public.darjas
          WHERE tenant_id = p_tenant_id AND is_demo = true) >= 3
    AND (SELECT count(*) FROM public.classes
          WHERE tenant_id = p_tenant_id AND is_demo = true) >= 4
    AND (SELECT count(*) FROM public.staff
          WHERE tenant_id = p_tenant_id AND is_demo = true) >= 4
    AND EXISTS (SELECT 1 FROM public.accounts
                 WHERE tenant_id = p_tenant_id AND is_demo = true
                   AND code LIKE 'CASH-01%')
    AND EXISTS (SELECT 1 FROM public.accounts
                 WHERE tenant_id = p_tenant_id AND is_demo = true
                   AND code LIKE 'BANK-01%')
    AND EXISTS (SELECT 1 FROM public.fee_structures
                 WHERE tenant_id = p_tenant_id AND is_demo = true)
    AND (SELECT count(*) FROM public.fee_items
          WHERE tenant_id = p_tenant_id AND is_demo = true) >= 3;

  -- Tenant must exist and not be suspended.
  IF NOT EXISTS (SELECT 1 FROM public.tenants WHERE id = p_tenant_id) THEN
    RAISE EXCEPTION 'demo_install: tenant not found';
  END IF;

  IF v_core THEN
    -- Top-up: reuse the existing demo core rows (original order).
    SELECT array_agg(id ORDER BY roll_no) INTO student_ids
      FROM public.students
     WHERE tenant_id = p_tenant_id AND is_demo = true
       AND roll_no LIKE 'DEMO-2026-%';
    SELECT array_agg(id ORDER BY order_num) INTO v_darjas
      FROM public.darjas WHERE tenant_id = p_tenant_id AND is_demo = true;
    SELECT array_agg(id ORDER BY CASE name
             WHEN 'ناظرہ (الف)' THEN 1 WHEN 'ناظرہ (ب)' THEN 2
             WHEN 'حفظ (الف)' THEN 3 ELSE 4 END)
      INTO v_classes
      FROM public.classes WHERE tenant_id = p_tenant_id AND is_demo = true;
    SELECT array_agg(id ORDER BY phone) INTO staff_ids
      FROM public.staff WHERE tenant_id = p_tenant_id AND is_demo = true;
    SELECT id INTO a_cash FROM public.accounts
     WHERE tenant_id = p_tenant_id AND is_demo = true AND code LIKE 'CASH-01%'
     ORDER BY code LIMIT 1;
    SELECT id INTO a_bank FROM public.accounts
     WHERE tenant_id = p_tenant_id AND is_demo = true AND code LIKE 'BANK-01%'
     ORDER BY code LIMIT 1;
    student_ids := student_ids[1:12];
    v_darjas := v_darjas[1:3];
    v_classes := v_classes[1:4];
    staff_ids := staff_ids[1:4];
    SELECT id INTO fs1 FROM public.fee_structures
     WHERE tenant_id = p_tenant_id AND is_demo = true LIMIT 1;
    SELECT id INTO fi1 FROM public.fee_items
     WHERE tenant_id = p_tenant_id AND is_demo = true AND name = 'ٹیوشن فیس';
    SELECT id INTO fi2 FROM public.fee_items
     WHERE tenant_id = p_tenant_id AND is_demo = true AND name = 'داخلہ فیس';
    SELECT id INTO fi3 FROM public.fee_items
     WHERE tenant_id = p_tenant_id AND is_demo = true AND name = 'امتحانی فیس';
  ELSE
  -- ══ 092 conflict-safe core ══
  -- A tenant may already hold NON-demo rows with demo-style keys
  -- (live demo-madrassa: INV-DEMO-001 etc. with is_demo=false), or a
  -- partial demo core. Every entity is lookup-or-insert: existing
  -- demo rows are reused; a key held by a non-demo row is never
  -- taken over or re-flagged — the demo row is inserted under a
  -- suffixed key (-2, -3, …) instead. demo_remove stays scoped to
  -- is_demo=true, so user rows are never deleted.
  -- Darjas: reuse by name (demo first); a user's own same-named
  -- darja simply hosts the demo classes and survives demo_remove.
  v_darjas := '{}';
  FOR i IN 1..3 LOOP
    v_name := (ARRAY['ناظرہ قرآن','حفظ قرآن','درجہ اول'])[i];
    SELECT id INTO v_found FROM public.darjas
     WHERE tenant_id = p_tenant_id AND name = v_name
     ORDER BY is_demo DESC LIMIT 1;
    IF v_found IS NULL THEN
      v_found := gen_random_uuid();
      INSERT INTO public.darjas (id, tenant_id, name, name_urdu, name_en, order_num, is_active, is_demo)
      VALUES (v_found, p_tenant_id, v_name, v_name,
              (ARRAY['Nazra Quran','Hifz-e-Quran','Grade 1'])[i], i, true, true);
    END IF;
    v_darjas := v_darjas || v_found;
  END LOOP;

  -- Classes: reuse by (name, darja), demo first.
  v_classes := '{}';
  FOR i IN 1..4 LOOP
    v_name := (ARRAY['ناظرہ (الف)','ناظرہ (ب)','حفظ (الف)','درجہ اول (الف)'])[i];
    SELECT id INTO v_found FROM public.classes
     WHERE tenant_id = p_tenant_id AND name = v_name
       AND darja_id = v_darjas[(ARRAY[1,1,2,3])[i]]
     ORDER BY is_demo DESC LIMIT 1;
    IF v_found IS NULL THEN
      v_found := gen_random_uuid();
      INSERT INTO public.classes (id, tenant_id, darja_id, name, capacity, is_active, is_demo)
      VALUES (v_found, p_tenant_id, v_darjas[(ARRAY[1,1,2,3])[i]], v_name,
              (ARRAY[30,30,25,35])[i], true, true);
    END IF;
    v_classes := v_classes || v_found;
  END LOOP;

  -- Students (12): roll_no is UNIQUE(tenant_id, roll_no) for live
  -- rows; suffix the roll when a non-demo student holds it. The
  -- identity index (tenant, name, father, class) is dodged by a
  -- ' (ڈیمو)' name suffix when that exact child already exists in
  -- the (possibly reused) class.
  student_ids := '{}';
  FOR i IN 1..12 LOOP
    v_n := 1;
    LOOP
      v_key := 'DEMO-2026-' || lpad(i::text, 3, '0')
               || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END;
      SELECT id, is_demo INTO v_found, v_flag FROM public.students
       WHERE tenant_id = p_tenant_id AND roll_no = v_key
         AND deleted_at IS NULL;
      IF v_found IS NOT NULL AND v_flag THEN EXIT; END IF;  -- reuse demo
      IF v_found IS NULL THEN
        v_name := v_names[i];
        IF EXISTS (SELECT 1 FROM public.students
                    WHERE tenant_id = p_tenant_id AND deleted_at IS NULL
                      AND lower(btrim(COALESCE(name, ''))) = lower(btrim(v_names[i]))
                      AND lower(btrim(COALESCE(father_name, ''))) = lower(btrim(v_fathers[i]))
                      AND class_id = v_classes[((i - 1) % 4) + 1]) THEN
          v_name := v_names[i] || ' (ڈیمو)';
        END IF;
        v_found := gen_random_uuid();
        INSERT INTO public.students
          (id, tenant_id, roll_no, name, father_name, darja_id, class_id,
           phone, address, date_of_admit, is_active, is_demo)
        VALUES
          (v_found, p_tenant_id, v_key, v_name, v_fathers[i],
           v_darjas[((i - 1) % 3) + 1], v_classes[((i - 1) % 4) + 1],
           '0301-2000' || lpad(i::text, 3, '0'), 'لاہور',
           CURRENT_DATE - 90, true, true);
        EXIT;
      END IF;
      v_n := v_n + 1;  -- non-demo row holds this roll; try suffix
    END LOOP;
    student_ids := student_ids || v_found;
  END LOOP;

  -- Staff (4): no unique key; reuse demo rows by phone, else insert.
  staff_ids := '{}';
  FOR i IN 1..4 LOOP
    SELECT id INTO v_found FROM public.staff
     WHERE tenant_id = p_tenant_id AND is_demo = true
       AND phone = '0301-300000' || i::text LIMIT 1;
    IF v_found IS NULL THEN
      v_found := gen_random_uuid();
      INSERT INTO public.staff
        (id, tenant_id, name, father_name, designation, department, phone, salary, joining_date, is_active, is_demo)
      VALUES
        (v_found, p_tenant_id,
         (ARRAY['قاری محمد یوسف','مولانا عبدالرحمن','محمد عمران','حافظ محمد طاہر'])[i],
         (ARRAY['حاجی عبداللہ','مفتی محمد شفیع','محمد صدیق','محمد رفیق'])[i],
         (ARRAY['استاد','استاد','محاسب','مہتمم'])[i],
         (ARRAY['ناظرہ','حفظ','انتظامیہ','انتظامیہ'])[i],
         '0301-300000' || i::text,
         (ARRAY[35000,40000,45000,60000])[i],
         CURRENT_DATE - (ARRAY[400,500,300,700])[i], true, true);
    END IF;
    staff_ids := staff_ids || v_found;
  END LOOP;

  -- Fee structure: UNIQUE(tenant_id, name, academic_year). Reuse a
  -- demo one; suffix the name when a non-demo structure holds it.
  SELECT id INTO fs1 FROM public.fee_structures
   WHERE tenant_id = p_tenant_id AND is_demo = true
     AND name LIKE 'ماہانہ فیس 2026%' ORDER BY name LIMIT 1;
  IF fs1 IS NULL THEN
    v_n := 1;
    LOOP
      v_key := 'ماہانہ فیس 2026'
               || CASE WHEN v_n = 1 THEN '' ELSE ' (' || v_n::text || ')' END;
      EXIT WHEN NOT EXISTS (SELECT 1 FROM public.fee_structures
                             WHERE tenant_id = p_tenant_id AND name = v_key
                               AND academic_year = '2026-27');
      v_n := v_n + 1;
    END LOOP;
    fs1 := gen_random_uuid();
    INSERT INTO public.fee_structures (id, tenant_id, name, name_urdu, academic_year, is_active, is_demo)
    VALUES (fs1, p_tenant_id, v_key, v_key, '2026-27', true, true);
  END IF;
  -- Fee items: reuse by (structure, name), else insert.
  FOR i IN 1..3 LOOP
    v_name := (ARRAY['ٹیوشن فیس','داخلہ فیس','امتحانی فیس'])[i];
    SELECT id INTO v_found FROM public.fee_items
     WHERE tenant_id = p_tenant_id AND fee_structure_id = fs1
       AND name = v_name LIMIT 1;
    IF v_found IS NULL THEN
      v_found := gen_random_uuid();
      INSERT INTO public.fee_items (id, tenant_id, fee_structure_id, name, name_urdu, amount, frequency, is_active, is_demo)
      VALUES (v_found, p_tenant_id, fs1, v_name, v_name,
              (ARRAY[500,1000,300])[i],
              (ARRAY['monthly','one_time','quarterly'])[i], true, true);
    END IF;
    IF i = 1 THEN fi1 := v_found;
    ELSIF i = 2 THEN fi2 := v_found;
    ELSE fi3 := v_found; END IF;
  END LOOP;

  -- Accounts: UNIQUE(tenant_id, code). Reuse demo, suffix code when
  -- a non-demo account holds CASH-01 / BANK-01.
  FOR i IN 1..2 LOOP
    v_key := (ARRAY['CASH-01','BANK-01'])[i];
    SELECT id INTO v_found FROM public.accounts
     WHERE tenant_id = p_tenant_id AND is_demo = true
       AND code LIKE v_key || '%' ORDER BY code LIMIT 1;
    IF v_found IS NULL THEN
      v_n := 1;
      LOOP
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.accounts
                               WHERE tenant_id = p_tenant_id
                                 AND code = v_key || CASE WHEN v_n = 1 THEN ''
                                                          ELSE '-' || v_n::text END);
        v_n := v_n + 1;
      END LOOP;
      v_found := gen_random_uuid();
      INSERT INTO public.accounts (id, tenant_id, code, name, name_urdu, account_type, opening_balance, is_active, is_demo)
      VALUES (v_found, p_tenant_id,
              v_key || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END,
              (ARRAY['نقد','بینک اکاؤنٹ'])[i], (ARRAY['نقد','بینک اکاؤنٹ'])[i],
              'asset', (ARRAY[50000,200000])[i], true, true);
    END IF;
    IF i = 1 THEN a_cash := v_found; ELSE a_bank := v_found; END IF;
  END LOOP;

  -- Invoices + items + payments (6 invoices, 4 paid):
  -- UNIQUE(tenant_id, invoice_number) and UNIQUE(tenant_id,
  -- receipt_number) on payments. Skip a slot whose demo invoice
  -- already exists for that student; suffix numbers held by
  -- non-demo rows (the live INV-DEMO-001 failure).
  FOR i IN 1..6 LOOP
    IF EXISTS (SELECT 1 FROM public.invoices
                WHERE tenant_id = p_tenant_id AND is_demo = true
                  AND student_id = student_ids[i]
                  AND invoice_number LIKE 'INV-DEMO-' || lpad(i::text, 3, '0') || '%') THEN
      CONTINUE;
    END IF;
    DECLARE
      inv uuid := gen_random_uuid();
      itm uuid := gen_random_uuid();
    BEGIN
      v_n := 1;
      LOOP
        v_key := 'INV-DEMO-' || lpad(i::text, 3, '0')
                 || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.invoices
                               WHERE tenant_id = p_tenant_id
                                 AND invoice_number = v_key);
        v_n := v_n + 1;
      END LOOP;
      INSERT INTO public.invoices
        (id, invoice_number, tenant_id, student_id, fee_structure_id,
         billing_month, issue_date, due_date, subtotal, status, is_demo)
      VALUES
        (inv, v_key, p_tenant_id, student_ids[i], fs1,
         to_char(CURRENT_DATE, 'YYYY-MM'), CURRENT_DATE - 5, CURRENT_DATE + 10,
         500, 'issued', true);
      INSERT INTO public.invoice_items
        (id, tenant_id, invoice_id, fee_item_id, description, quantity, unit_amount, is_demo)
      VALUES
        (itm, p_tenant_id, inv, fi1, 'ٹیوشن فیس', 1, 500, true);
      IF i <= 4 THEN
        v_n := 1;
        LOOP
          v_key := 'R-DEMO-' || lpad(i::text, 3, '0')
                   || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END;
          EXIT WHEN NOT EXISTS (SELECT 1 FROM public.payments
                                 WHERE tenant_id = p_tenant_id
                                   AND receipt_number = v_key);
          v_n := v_n + 1;
        END LOOP;
        INSERT INTO public.payments
          (id, tenant_id, student_id, invoice_id, account_id, amount,
           payment_date, method, receipt_number, status, is_demo)
        VALUES
          (gen_random_uuid(), p_tenant_id, student_ids[i], inv, a_cash, 500,
           CURRENT_DATE - 2, 'cash', v_key, 'draft', true);
      END IF;
    END;
  END LOOP;

  -- Income / expenses: UNIQUE(tenant_id, receipt_number) on income.
  -- Guarded so a partial-core re-run does not duplicate them.
  IF NOT EXISTS (SELECT 1 FROM public.income
                  WHERE tenant_id = p_tenant_id AND is_demo = true
                    AND receipt_number LIKE 'IN-DEMO-00%') THEN
    FOR i IN 1..2 LOOP
      v_n := 1;
      LOOP
        v_key := 'IN-DEMO-00' || i::text
                 || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.income
                               WHERE tenant_id = p_tenant_id
                                 AND receipt_number = v_key);
        v_n := v_n + 1;
      END LOOP;
      INSERT INTO public.income (id, tenant_id, source_type, donor_name, amount, account_id, received_date, receipt_number, description, status, is_demo)
      VALUES
        (gen_random_uuid(), p_tenant_id, 'donation',
         (ARRAY['الحاج محمد بشیر','محمد فاروق'])[i],
         (ARRAY[25000,15000])[i],
         (ARRAY[a_cash, a_bank])[i],
         CURRENT_DATE - (ARRAY[10,3])[i], v_key,
         (ARRAY['عطیہ برائے مدرسہ','ماہانہ چندہ'])[i], 'draft', true);
    END LOOP;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.expenses
                  WHERE tenant_id = p_tenant_id AND is_demo = true
                    AND description IN ('بجلی کا بل','مرمت کا کام')) THEN
    INSERT INTO public.expenses (id, tenant_id, category, recipient, amount, account_id, expense_date, description, status, is_demo)
    VALUES
      (gen_random_uuid(), p_tenant_id, 'utilities', 'لیسکو', 8500, a_cash, CURRENT_DATE - 7, 'بجلی کا بل', 'draft', true),
      (gen_random_uuid(), p_tenant_id, 'maintenance', 'مستری محمد خان', 12000, a_cash, CURRENT_DATE - 4, 'مرمت کا کام', 'draft', true);
  END IF;

  -- Post the finance rows (draft → posted), like real usage.
  UPDATE public.payments SET status = 'posted'
   WHERE tenant_id = p_tenant_id AND is_demo = true AND status = 'draft';
  UPDATE public.income SET status = 'posted'
   WHERE tenant_id = p_tenant_id AND is_demo = true AND status = 'draft';
  UPDATE public.expenses SET status = 'posted'
   WHERE tenant_id = p_tenant_id AND is_demo = true AND status = 'draft';

  -- Announcements + exam (title/name guarded against duplicates).
  INSERT INTO public.announcements (id, tenant_id, title, body, target_role, is_active, is_demo)
  SELECT gen_random_uuid(), p_tenant_id, v.title, v.body, 'all', true, true
    FROM (VALUES
      ('داخلے جاری ہیں', 'نئے تعلیمی سال کے داخلے جاری ہیں۔ خواہشمند حضرات دفتر سے رابطہ کریں۔'),
      ('ماہانہ امتحان', 'اگلے ہفتے ماہانہ امتحان ہوگا۔ تمام طلبہ تیاری کریں۔')
    ) AS v(title, body)
   WHERE NOT EXISTS (SELECT 1 FROM public.announcements a
                      WHERE a.tenant_id = p_tenant_id AND a.is_demo = true
                        AND a.title = v.title);
  INSERT INTO public.exams (id, tenant_id, name, class_id, exam_date, total_marks, is_demo)
  SELECT gen_random_uuid(), p_tenant_id, 'ماہانہ امتحان — ناظرہ',
         v_classes[1], CURRENT_DATE + 7, 100, true
   WHERE NOT EXISTS (SELECT 1 FROM public.exams
                      WHERE tenant_id = p_tenant_id AND is_demo = true
                        AND name = 'ماہانہ امتحان — ناظرہ');

  END IF;

  -- ── Graduated demo students (alumni screen) ──
  SELECT id INTO v_alum1 FROM public.students
   WHERE tenant_id = p_tenant_id AND is_demo = true
     AND roll_no LIKE 'DEMO-ALUM-001%' ORDER BY roll_no LIMIT 1;
  IF v_alum1 IS NULL THEN
    v_n := 1;
    LOOP
      v_key := 'DEMO-ALUM-001'
               || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END;
      EXIT WHEN NOT EXISTS (SELECT 1 FROM public.students
                             WHERE tenant_id = p_tenant_id
                               AND roll_no = v_key AND deleted_at IS NULL);
      v_n := v_n + 1;
    END LOOP;
    v_alum1 := gen_random_uuid();
    INSERT INTO public.students
      (id, tenant_id, roll_no, name, father_name, darja_id, class_id,
       phone, address, date_of_admit, is_active, status, is_demo)
    VALUES (v_alum1, p_tenant_id, v_key, 'حافظ محمد اسامہ',
       'محمد رمضان', v_darjas[2], NULL, '0301-2000011', 'لاہور',
       CURRENT_DATE - 1400, false, 'graduated', true);
  END IF;
  SELECT id INTO v_alum2 FROM public.students
   WHERE tenant_id = p_tenant_id AND is_demo = true
     AND roll_no LIKE 'DEMO-ALUM-002%' ORDER BY roll_no LIMIT 1;
  IF v_alum2 IS NULL THEN
    v_n := 1;
    LOOP
      v_key := 'DEMO-ALUM-002'
               || CASE WHEN v_n = 1 THEN '' ELSE '-' || v_n::text END;
      EXIT WHEN NOT EXISTS (SELECT 1 FROM public.students
                             WHERE tenant_id = p_tenant_id
                               AND roll_no = v_key AND deleted_at IS NULL);
      v_n := v_n + 1;
    END LOOP;
    v_alum2 := gen_random_uuid();
    INSERT INTO public.students
      (id, tenant_id, roll_no, name, father_name, darja_id, class_id,
       phone, address, date_of_admit, is_active, status, is_demo)
    VALUES (v_alum2, p_tenant_id, v_key, 'مولانا محمد شعیب',
       'عبدالحمید', v_darjas[3], NULL, '0301-2000012', 'لاہور',
       CURRENT_DATE - 1800, false, 'graduated', true);
  END IF;

  -- ══ 091 module sections (operations/finance) ══
-- ═══════════════════════════════════════════════════════════════════
-- Fragment B (operations/finance) for migration 091 demo_install.
-- Splice INSIDE demo_install, AFTER the existing seed's finance
-- draft→posted UPDATEs and BEFORE the ledger-transaction is_demo
-- flagging step (this fragment posts income/expenses; the flag step
-- must see those ledger rows — see fragB_notes.md).
-- Assumes in scope: p_tenant_id, student_ids uuid[12],
-- v_classes uuid[4], v_darjas uuid[3], staff_ids uuid[4]
-- (1,2 teachers, 3 accountant, 4 muhtamim), a_cash, a_bank, fs1,
-- fi1..fi3. Assumes 091 has added is_demo to every table below that
-- lacked it. Every section is top-up idempotent: guarded on
-- "no demo rows yet for this table+tenant".
-- Money is NUMERIC rupees everywhere except fee_installment_plans /
-- fee_installments, which are paisa (bigint) by schema.
-- ═══════════════════════════════════════════════════════════════════

-- ── B1. fees: monthly dues, current + last month, 12 students ─────
-- fees has NO status column; client derives it (fee.dart
-- deriveStatusPaisa): paid>=due → paid; else due_date < today →
-- past_due (even if part-paid); else paid>0 → partial; else pending.
-- Amount 500 = fi1 tuition fee. Last month due date is the 10th of
-- last month (always past); current month due in 7 days (always
-- future, so partial/pending actually render as such).
-- Mix: last month 8 paid / 2 part-paid past_due / 2 unpaid past_due;
--      current    6 paid / 3 partial / 3 pending.
DECLARE
  b_i int;
  b_last_paid numeric[] := ARRAY[500,500,500,500,500,500,500,500,250,250,0,0];
  b_cur_paid  numeric[] := ARRAY[500,500,500,500,500,500,250,250,250,0,0,0];
  b_last_due date := (date_trunc('month', CURRENT_DATE)
                      - interval '1 month' + interval '9 days')::date;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.fees
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    FOR b_i IN 1..12 LOOP
      INSERT INTO public.fees
        (tenant_id, student_id, month, amount_due, amount_paid,
         due_date, paid_date, is_demo)
      VALUES
        (p_tenant_id, student_ids[b_i],
         to_char(CURRENT_DATE - interval '1 month', 'YYYY-MM'),
         500, b_last_paid[b_i], b_last_due,
         CASE WHEN b_last_paid[b_i] > 0 THEN b_last_due - 3 END, true),
        (p_tenant_id, student_ids[b_i],
         to_char(CURRENT_DATE, 'YYYY-MM'),
         500, b_cur_paid[b_i], CURRENT_DATE + 7,
         CASE WHEN b_cur_paid[b_i] > 0 THEN CURRENT_DATE - 2 END, true)
      ON CONFLICT DO NOTHING;
    END LOOP;
  END IF;
END;

-- ── B2. fee_installment_plans + fee_installments (2 students) ─────
-- A plan is a schedule over fees, never a second ledger
-- (installments.dart): baseline_paid_paisa = student's total
-- fees.amount_paid at plan creation; progress = current paid −
-- baseline, allocated oldest-first. Amounts here are PAISA.
-- Student 9: remaining 500 (250 last + 250 current) → 2 × 250,
--   first already overdue, second upcoming.
-- Student 10: remaining 750 (250 last + 500 current) → 3 × 250,
--   all upcoming. Progress is 0 at seed time for both.
DECLARE
  b_plan9  uuid := gen_random_uuid();
  b_plan10 uuid := gen_random_uuid();
  b_base9  bigint;
  b_base10 bigint;
  b_inserted uuid;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.fee_installment_plans
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    SELECT COALESCE(sum(amount_paid), 0)::bigint * 100 INTO b_base9
      FROM public.fees
     WHERE tenant_id = p_tenant_id AND student_id = student_ids[9];
    SELECT COALESCE(sum(amount_paid), 0)::bigint * 100 INTO b_base10
      FROM public.fees
     WHERE tenant_id = p_tenant_id AND student_id = student_ids[10];

    -- ux_fee_installment_plans_active_student: a non-demo active
    -- plan for a demo student wins; installments follow only plans
    -- actually inserted (FK would otherwise fail).
    INSERT INTO public.fee_installment_plans
      (id, tenant_id, student_id, total_paisa, baseline_paid_paisa,
       installment_count, status, note, is_demo)
    VALUES
      (b_plan9, p_tenant_id, student_ids[9], 50000, b_base9, 2,
       'active', 'بقایا فیس دو قسطوں میں ادا ہوگی', true)
    ON CONFLICT DO NOTHING
    RETURNING id INTO b_inserted;
    IF b_inserted IS NOT NULL THEN
      INSERT INTO public.fee_installments
        (tenant_id, plan_id, seq, amount_paisa, due_on, is_demo)
      VALUES
        (p_tenant_id, b_plan9, 1, 25000, CURRENT_DATE - 5,  true),
        (p_tenant_id, b_plan9, 2, 25000, CURRENT_DATE + 25, true)
      ON CONFLICT DO NOTHING;
    END IF;
    b_inserted := NULL;
    INSERT INTO public.fee_installment_plans
      (id, tenant_id, student_id, total_paisa, baseline_paid_paisa,
       installment_count, status, note, is_demo)
    VALUES
      (b_plan10, p_tenant_id, student_ids[10], 75000, b_base10, 3,
       'active', 'بقایا فیس تین ماہانہ قسطوں میں ادا ہوگی', true)
    ON CONFLICT DO NOTHING
    RETURNING id INTO b_inserted;
    IF b_inserted IS NOT NULL THEN
      INSERT INTO public.fee_installments
        (tenant_id, plan_id, seq, amount_paisa, due_on, is_demo)
      VALUES
        (p_tenant_id, b_plan10, 1, 25000, CURRENT_DATE + 5,  true),
        (p_tenant_id, b_plan10, 2, 25000, CURRENT_DATE + 35, true),
        (p_tenant_id, b_plan10, 3, 25000, CURRENT_DATE + 65, true)
      ON CONFLICT DO NOTHING;
    END IF;
  END IF;
END;

-- ── B3. donors + donations (income, fund = source_type) ───────────
-- Client fund values (donations.dart DonationFund): zakat, sadqa
-- (NOT 'sadaqah'), fitrana, donation (= چندہ/chanda), construction,
-- other. Guard is on donors: income already holds demo rows from
-- the existing seed. Draft → posted like the existing seed; posting
-- writes the ledger row (category = fund) which the parent's flag
-- step must then catch — this section MUST precede that step.
DECLARE
  b_donors uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(),
                           gen_random_uuid(), gen_random_uuid(),
                           gen_random_uuid()];
  b_income uuid[] := '{}';
  b_id uuid;
  b_i int;
  b_fund text[] := ARRAY['zakat','sadqa','fitrana','donation',
                         'construction','donation'];
  b_donor_idx int[] := ARRAY[1,2,3,4,5,2];
  b_amount numeric[] := ARRAY[50000,10000,7500,20000,100000,5000];
  b_days int[] := ARRAY[12,6,20,4,15,2];
  b_method text[] := ARRAY['bank_transfer','cash','cash',
                           'bank_transfer','bank_transfer','easypaisa'];
  b_desc text[] := ARRAY['زکوٰۃ برائے مستحق طلبہ','صدقہ برائے مدرسہ',
                         'فطرانہ','ماہانہ چندہ','تعمیرِ مسجد و مدرسہ',
                         'چندہ برائے لنگر'];
  b_found uuid;
  b_n int;
  b_key text;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.donors
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    -- ux_donors_tenant_phone: reuse an existing donor with the demo
    -- phone (demo income then references the user's donor; remove
    -- deletes the income, never the donor).
    FOR b_i IN 1..5 LOOP
      SELECT id INTO b_found FROM public.donors
       WHERE tenant_id = p_tenant_id
         AND phone = '0301-400000' || b_i::text
       ORDER BY is_demo DESC LIMIT 1;
      IF b_found IS NOT NULL THEN
        b_donors[b_i] := b_found;
      ELSE
        INSERT INTO public.donors
          (id, tenant_id, name, phone, address, notes, is_demo)
        VALUES
          (b_donors[b_i], p_tenant_id,
           (ARRAY['الحاج محمد رمضان','محمد سلیم','حاجی عبدالستار',
                  'چوہدری محمد اشرف','الحاجہ فاطمہ بی بی'])[b_i],
           '0301-400000' || b_i::text,
           (ARRAY['لاہور','لاہور','قصور','لاہور','لاہور'])[b_i],
           (ARRAY['زکوٰۃ کے باقاعدہ عطیہ دہندہ','ماہانہ چندہ',NULL,NULL,
                  'تعمیر کے لیے عطیہ'])[b_i], true);
      END IF;
    END LOOP;

    FOR b_i IN 1..6 LOOP
      b_id := gen_random_uuid();
      b_income := b_income || b_id;
      -- income receipt UNIQUE(tenant_id, receipt_number): suffix
      -- when a non-demo row holds IN-DEMO-10x.
      b_n := 1;
      LOOP
        b_key := 'IN-DEMO-' || (100 + b_i)::text
                 || CASE WHEN b_n = 1 THEN '' ELSE '-' || b_n::text END;
        EXIT WHEN NOT EXISTS (SELECT 1 FROM public.income
                               WHERE tenant_id = p_tenant_id
                                 AND receipt_number = b_key);
        b_n := b_n + 1;
      END LOOP;
      INSERT INTO public.income
        (id, tenant_id, source_type, donor_id, donor_name, amount,
         account_id, received_date, receipt_number, description,
         method, status, is_demo)
      VALUES
        (b_id, p_tenant_id, b_fund[b_i], b_donors[b_donor_idx[b_i]],
         (SELECT name FROM public.donors WHERE id = b_donors[b_donor_idx[b_i]]),
         b_amount[b_i],
         CASE WHEN b_method[b_i] = 'bank_transfer' THEN a_bank ELSE a_cash END,
         CURRENT_DATE - b_days[b_i],
         b_key,
         b_desc[b_i], b_method[b_i], 'draft', true);
    END LOOP;

    UPDATE public.income SET status = 'posted'
     WHERE id = ANY (b_income) AND status = 'draft';
  END IF;
END;

-- ── B4. salary_payments: current month, 4 staff ───────────────────
-- Follows the salary_pay RPC pattern (072): a posted expense
-- (category='salary', recipient = staff name, amount = net,
-- description 'تنخواہ YYYY-MM — name') linked from salary_payments;
-- payslip_number left NULL so trg_salary_fill_payslip mints
-- PAY-00000001…. Two deliberate deviations from the RPC, both forced
-- by demo_install having no auth user: approved_by/recorded_by stay
-- NULL, and the expense goes draft → posted in one step (the path
-- the existing seed already proves the transition guard allows)
-- instead of draft → approved → posted. account_id stays NULL,
-- exactly as the RPC leaves it.
-- Gross = staff.salary from the existing seed (35k/40k/45k/60k);
-- one absence deduction, one advance deduction.
DECLARE
  b_i int;
  b_gross numeric[] := ARRAY[35000,40000,45000,60000];
  b_advance numeric[] := ARRAY[0,0,5000,0];
  b_absence numeric[] := ARRAY[0,1000,0,0];
  b_method text[] := ARRAY['cash','cash','bank_transfer','bank_transfer'];
  b_name text;
  b_expense uuid;
  b_expenses uuid[] := '{}';
  b_month text := to_char(CURRENT_DATE, 'YYYY-MM');
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.salary_payments
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    FOR b_i IN 1..4 LOOP
      -- ux_salary_posted_month: a non-demo posted salary for this
      -- staff+month wins; skip (and skip its expense) entirely.
      CONTINUE WHEN EXISTS (SELECT 1 FROM public.salary_payments
                             WHERE tenant_id = p_tenant_id
                               AND staff_id = staff_ids[b_i]
                               AND salary_month = b_month
                               AND status = 'posted');
      SELECT name INTO b_name FROM public.staff WHERE id = staff_ids[b_i];
      b_expense := gen_random_uuid();
      b_expenses := b_expenses || b_expense;
      INSERT INTO public.expenses
        (id, tenant_id, category, recipient, amount, expense_date,
         description, status, is_demo)
      VALUES
        (b_expense, p_tenant_id, 'salary', b_name,
         b_gross[b_i] - b_advance[b_i] - b_absence[b_i],
         CURRENT_DATE - 1,
         'تنخواہ ' || b_month || ' — ' || b_name, 'draft', true);
      INSERT INTO public.salary_payments
        (tenant_id, staff_id, expense_id, salary_month, gross_amount,
         advance_deduction, absence_deduction, other_deduction,
         deduction_note, net_amount, method, paid_on, status, is_demo)
      VALUES
        (p_tenant_id, staff_ids[b_i], b_expense, b_month, b_gross[b_i],
         b_advance[b_i], b_absence[b_i], 0,
         CASE WHEN b_advance[b_i] > 0 THEN 'پیشگی رقم کی کٹوتی'
              WHEN b_absence[b_i] > 0 THEN 'ایک دن کی غیر حاضری'
         END,
         b_gross[b_i] - b_advance[b_i] - b_absence[b_i],
         b_method[b_i], CURRENT_DATE - 1, 'posted', true);
    END LOOP;
    -- Post after all four exist; ledger rows (category='salary')
    -- are created here and must be caught by the parent's flag step.
    UPDATE public.expenses SET status = 'posted'
     WHERE id = ANY (b_expenses) AND status = 'draft';
  END IF;
END;

-- ── B5. hostel_rooms + hostel_allocations + hostel_roll_calls ─────
DECLARE
  b_rooms uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(),
                          gen_random_uuid()];
  b_i int;
  b_room_of int[] := ARRAY[1,1,1,2,2,2,3,3];
  b_today text[] := ARRAY['present','present','absent','present',
                          'on_leave','present','present','present'];
  b_yday text[] := ARRAY['present','present','present','present',
                         'present','present','absent','present'];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.hostel_rooms
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.hostel_rooms
      (id, tenant_id, name, block, floor, capacity, notes, is_demo)
    VALUES
      (b_rooms[1], p_tenant_id, 'کمرہ نمبر 1', 'الف', 'پہلی منزل', 6,
       'حفظ کے طلبہ', true),
      (b_rooms[2], p_tenant_id, 'کمرہ نمبر 2', 'الف', 'پہلی منزل', 6,
       'ناظرہ کے طلبہ', true),
      (b_rooms[3], p_tenant_id, 'کمرہ نمبر 3', 'ب', 'دوسری منزل', 4,
       NULL, true);

    FOR b_i IN 1..8 LOOP
      INSERT INTO public.hostel_allocations
        (tenant_id, room_id, student_id, bed_no, allocated_on, is_demo)
      VALUES
        (p_tenant_id, b_rooms[b_room_of[b_i]], student_ids[b_i],
         'بستر ' || b_i::text, CURRENT_DATE - 60, true)
      ON CONFLICT DO NOTHING;
      INSERT INTO public.hostel_roll_calls
        (tenant_id, room_id, student_id, roll_date, status, is_demo)
      VALUES
        (p_tenant_id, b_rooms[b_room_of[b_i]], student_ids[b_i],
         CURRENT_DATE, b_today[b_i], true),
        (p_tenant_id, b_rooms[b_room_of[b_i]], student_ids[b_i],
         CURRENT_DATE - 1, b_yday[b_i], true)
      ON CONFLICT DO NOTHING;
    END LOOP;
  END IF;
END;

-- ── B6. library_books (10) + book_issues (6) ──────────────────────
-- Client derives availability as total_copies − active issues and
-- no longer trusts available_copies (library.dart), but the stored
-- column is still set consistently. Book 4 has 1 copy, issued and
-- overdue, so status='issued' and available_copies=0.
-- Issues: 3 current, 1 overdue, 2 returned (one late with fine).
-- borrower_id is TEXT in the schema; client stores the student id.
DECLARE
  b_books uuid[] := '{}';
  b_i int;
  b_titles text[] := ARRAY['بہارِ شریعت','فتاویٰ رضویہ','سیرت النبی ﷺ',
    'ریاض الصالحین','مشکوٰۃ المصابیح','تعلیم الاسلام','قصص الانبیاء',
    'اردو قواعد','حیاتِ اعلیٰ حضرت','گلستانِ سعدی'];
  b_authors text[] := ARRAY['مفتی محمد امجد علی اعظمی','اعلیٰ حضرت امام احمد رضا خان',
    'علامہ شبلی نعمانی','امام نووی','خطیب تبریزی','مفتی کفایت اللہ',
    'حافظ ابن کثیر','مولوی عبدالحق','مولانا ظفر الدین بہاری','شیخ سعدی'];
  b_subjects text[] := ARRAY['فقہ','فتاویٰ','سیرت','حدیث','حدیث','عقائد و فقہ',
    'تاریخ','اردو ادب','سوانح','فارسی ادب'];
  b_total int[] := ARRAY[3,2,4,1,3,5,2,4,2,2];
  b_avail int[] := ARRAY[2,1,4,0,2,5,2,4,2,2];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.library_books
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    FOR b_i IN 1..10 LOOP
      b_books := b_books || gen_random_uuid();
      INSERT INTO public.library_books
        (id, tenant_id, title, author, subject, total_copies,
         available_copies, status, shelf, is_demo)
      VALUES
        (b_books[b_i], p_tenant_id, b_titles[b_i], b_authors[b_i],
         b_subjects[b_i], b_total[b_i], b_avail[b_i],
         CASE WHEN b_avail[b_i] = 0 THEN 'issued' ELSE 'available' END,
         'الماری ' || ((b_i - 1) % 3 + 1)::text, true);
    END LOOP;

    -- (book, student, issued_days_ago, due_in_days_from_today,
    --  returned_days_ago or NULL, fine)
    INSERT INTO public.book_issues
      (tenant_id, book_id, book_title, borrower_id, borrower_name,
       borrower_type, issued_at, due_at, returned_at, fine,
       is_returned, is_demo)
    SELECT p_tenant_id, b_books[v.book],
           (SELECT title FROM public.library_books WHERE id = b_books[v.book]),
           student_ids[v.student]::text,
           (SELECT name FROM public.students WHERE id = student_ids[v.student]),
           'student',
           now() - make_interval(days => v.issued_ago),
           now() + make_interval(days => v.due_in),
           CASE WHEN v.returned_ago IS NOT NULL
                THEN now() - make_interval(days => v.returned_ago) END,
           v.fine, v.returned_ago IS NOT NULL, true
      FROM (VALUES
        (1, 1,  5,   9, NULL::int, NULL::numeric),
        (2, 2,  3,  11, NULL,      NULL),
        (5, 4,  7,   7, NULL,      NULL),
        (4, 6, 25, -11, NULL,      NULL),
        (3, 3, 30, -16, 18,        0),
        (1, 5, 24, -10,  8,        20)
      ) AS v(book, student, issued_ago, due_in, returned_ago, fine);
  END IF;
END;

-- ── B7. transport_routes + transport_students + fee charges ───────
DECLARE
  b_routes uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid()];
  b_i int;
  b_fee numeric[] := ARRAY[1500,1500,1500,2000,2000,2000];
  b_stop text[] := ARRAY['چوک یتیم خانہ','بند روڈ','سمن آباد',
                         'اچھرہ','مزنگ','شادمان'];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.transport_routes
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.transport_routes
      (id, tenant_id, name, vehicle_no, driver_name, driver_phone,
       capacity, monthly_fee, notes, is_demo)
    VALUES
      (b_routes[1], p_tenant_id, 'روٹ الف — سمن آباد', 'LEA-1234',
       'محمد اقبال', '0301-5000001', 20, 1500, 'صبح 7 بجے روانگی', true),
      (b_routes[2], p_tenant_id, 'روٹ ب — شادمان', 'LEB-5678',
       'اللہ رکھا', '0301-5000002', 15, 2000, NULL, true);

    FOR b_i IN 1..6 LOOP
      INSERT INTO public.transport_students
        (tenant_id, route_id, student_id, stop_name, is_active, is_demo)
      VALUES
        (p_tenant_id, b_routes[CASE WHEN b_i <= 3 THEN 1 ELSE 2 END],
         student_ids[b_i], b_stop[b_i], true, true)
      ON CONFLICT DO NOTHING;
      INSERT INTO public.transport_fee_charges
        (tenant_id, student_id, route_id, month, amount, is_demo)
      VALUES
        (p_tenant_id, student_ids[b_i],
         b_routes[CASE WHEN b_i <= 3 THEN 1 ELSE 2 END],
         to_char(CURRENT_DATE - interval '1 month', 'YYYY-MM'),
         b_fee[b_i], true),
        (p_tenant_id, student_ids[b_i],
         b_routes[CASE WHEN b_i <= 3 THEN 1 ELSE 2 END],
         to_char(CURRENT_DATE, 'YYYY-MM'), b_fee[b_i], true)
      ON CONFLICT DO NOTHING;
    END LOOP;
  END IF;
END;

-- ── B8. masjid_prayer_times + masjid_duties + masjid_khutbah ──────
-- masjid_prayer_times is UNIQUE(tenant_id, prayer): a tenant with
-- real prayer times would collide, so ON CONFLICT DO NOTHING —
-- real rows win and are never flagged demo (remove leaves them).
DECLARE
  b_friday date := CURRENT_DATE
    - ((extract(dow FROM CURRENT_DATE)::int - 5 + 7) % 7);
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.masjid_prayer_times
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.masjid_prayer_times
      (tenant_id, prayer, adhan_time, jamaat_time, note, is_demo)
    VALUES
      (p_tenant_id, 'fajr',    '05:15', '05:45', NULL, true),
      (p_tenant_id, 'dhuhr',   '12:30', '13:00', NULL, true),
      (p_tenant_id, 'asr',     '16:15', '16:45', NULL, true),
      (p_tenant_id, 'maghrib', '18:05', '18:10', 'غروب کے فوراً بعد', true),
      (p_tenant_id, 'isha',    '19:45', '20:15', NULL, true),
      (p_tenant_id, 'jumuah',  '12:45', '13:30', 'خطبہ 13:00 بجے', true)
    ON CONFLICT (tenant_id, prayer) DO NOTHING;
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.masjid_duties
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.masjid_duties
      (tenant_id, duty_date, role, person_name, prayer, notes, is_demo)
    VALUES
      (p_tenant_id, CURRENT_DATE,     'imam',    'حافظ محمد طاہر', NULL, NULL, true),
      (p_tenant_id, CURRENT_DATE,     'muezzin', 'قاری محمد یوسف', NULL, NULL, true),
      (p_tenant_id, CURRENT_DATE,     'khadim',  'محمد عمران',     NULL, 'صفائی و انتظام', true),
      (p_tenant_id, CURRENT_DATE + 1, 'imam',    'مولانا عبدالرحمن', 'fajr', NULL, true),
      (p_tenant_id, CURRENT_DATE + 1, 'muezzin', 'قاری محمد یوسف', NULL, NULL, true),
      (p_tenant_id, CURRENT_DATE + 1, 'khadim',  'محمد عمران',     NULL, NULL, true);
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.masjid_khutbah
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.masjid_khutbah
      (tenant_id, khutbah_date, khateeb, topic, is_demo)
    VALUES
      (p_tenant_id, b_friday - 7, 'حافظ محمد طاہر',
       'والدین کے حقوق', true),
      (p_tenant_id, b_friday, 'حافظ محمد طاہر',
       'نماز کی اہمیت و فضیلت', true),
      (p_tenant_id, b_friday + 7, 'مولانا عبدالرحمن',
       'علمِ دین کی فضیلت', true);
  END IF;
END;

-- ── B9. canteen_items + canteen_sales ─────────────────────────────
-- Real sales go through canteen_record_sale, which decrements stock
-- atomically. Direct inserts bypass it, so stock below is the
-- REMAINING stock after the seeded sales (initial = stock + sold).
-- One item low (3 ≤ threshold 5), one out of stock (0).
DECLARE
  b_items uuid[] := '{}';
  b_i int;
  b_names text[] := ARRAY['سموسہ','بسکٹ کا پیکٹ','جوس','ٹافی','کیک','پانی کی بوتل'];
  b_price numeric[] := ARRAY[30,20,80,10,60,50];
  b_stock int[] := ARRAY[25,48,3,0,12,30];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.canteen_items
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    FOR b_i IN 1..6 LOOP
      b_items := b_items || gen_random_uuid();
      INSERT INTO public.canteen_items
        (id, tenant_id, name, price, stock, is_active, is_demo)
      VALUES
        (b_items[b_i], p_tenant_id, b_names[b_i], b_price[b_i],
         b_stock[b_i], true, true);
    END LOOP;

    -- (item, student, qty, days_ago); amount = qty × unit_price.
    INSERT INTO public.canteen_sales
      (tenant_id, item_id, student_id, qty, unit_price, amount,
       sold_on, is_demo)
    SELECT p_tenant_id, b_items[v.item], student_ids[v.student],
           v.qty, b_price[v.item], v.qty * b_price[v.item],
           CURRENT_DATE - v.days_ago, true
      FROM (VALUES
        (1, 1, 2, 0), (3, 2, 1, 0), (2, 3, 3, 1), (5, 4, 1, 1),
        (6, 5, 2, 2), (1, 6, 1, 2), (4, 7, 5, 3), (3, 8, 1, 3)
      ) AS v(item, student, qty, days_ago);
  END IF;
END;

-- ── B10. meetings: 2 past (with decisions) + 2 upcoming ───────────
DECLARE
  b_dummy int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.meetings
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.meetings
      (tenant_id, title, meeting_at, attendees, agenda, decisions, is_demo)
    VALUES
      (p_tenant_id, 'اساتذہ کی ماہانہ نشست',
       (CURRENT_DATE - 14) + time '11:00',
       'حافظ محمد طاہر، قاری محمد یوسف، مولانا عبدالرحمن، محمد عمران',
       'ماہانہ امتحان کی تیاری اور حاضری کا جائزہ',
       'ماہانہ امتحان اگلے ہفتے ہوگا؛ کمزور طلبہ کے لیے اضافی کلاس مقرر کی گئی۔',
       true),
      (p_tenant_id, 'مجلسِ شوریٰ کا اجلاس',
       (CURRENT_DATE - 5) + time '16:00',
       'حافظ محمد طاہر، محمد عمران، الحاج محمد رمضان',
       'تعمیراتی کام اور عطیات کا جائزہ',
       'تعمیر کا پہلا مرحلہ مکمل؛ دوسرے مرحلے کے لیے چندہ مہم شروع کی جائے۔',
       true),
      (p_tenant_id, 'والدین سے ملاقات',
       (CURRENT_DATE + 7) + time '10:00',
       'تمام اساتذہ و والدین',
       'طلبہ کی کارکردگی اور فیس بقایا جات', NULL, true),
      (p_tenant_id, 'سالانہ جلسہ کی تیاری',
       (CURRENT_DATE + 21) + time '15:00',
       'حافظ محمد طاہر، قاری محمد یوسف، مولانا عبدالرحمن',
       'سالانہ جلسہ دستار بندی کے انتظامات', NULL, true);
  END IF;
END;

-- ── B11. alumni_profiles (2) ──────────────────────────────────────
-- WARNING: alumni_screen lists students with status='graduated'
-- joined to these profiles. Demo students are active, so these rows
-- stay invisible until/unless the parent flips 2 demo students to
-- 'graduated' (not done here — that would distort class/fee counts).
DECLARE
  b_dummy int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.alumni_profiles
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.alumni_profiles
      (tenant_id, student_id, graduation_year, darja_completed,
       occupation, contact_phone, notes, is_demo)
    VALUES
      (p_tenant_id, v_alum1,
       extract(year FROM CURRENT_DATE)::int - 1, 'درجہ اول',
       'امام مسجد', '0301-2000011', 'حفظ مکمل کر کے فارغ التحصیل ہوئے', true),
      (p_tenant_id, v_alum2,
       extract(year FROM CURRENT_DATE)::int - 2, 'حفظ قرآن',
       'استادِ حفظ', '0301-2000012', NULL, true)
    ON CONFLICT DO NOTHING;
  END IF;
END;

-- ── B12. certificate_issuances (3) ────────────────────────────────
-- Serial format from certificate_mint (079):
-- M360-<year>-<seq 6>-<rand 4 hex>, minted off the same sequence so
-- demo serials can never collide with real ones (serial is globally
-- UNIQUE). NOTE: these verify as genuine via certificate_verify /
-- the public verify-certificate function until demo_remove runs.
DECLARE
  b_i int;
  b_student int[] := ARRAY[1,2,3];
  b_type text[] := ARRAY['character','character','transfer'];
  b_days int[] := ARRAY[30,12,45];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.certificate_issuances
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    FOR b_i IN 1..3 LOOP
      INSERT INTO public.certificate_issuances
        (tenant_id, student_id, cert_type, serial, student_name,
         issued_on, status, is_demo)
      VALUES
        (p_tenant_id, student_ids[b_student[b_i]], b_type[b_i],
         'M360-' || to_char(CURRENT_DATE - b_days[b_i], 'YYYY')
           || '-' || lpad(nextval('public.certificate_serial_seq')::text, 6, '0')
           || '-' || upper(substr(md5(random()::text
                     || clock_timestamp()::text), 1, 4)),
         (SELECT name FROM public.students
           WHERE id = student_ids[b_student[b_i]]),
         CURRENT_DATE - b_days[b_i], 'active', true)
      ON CONFLICT DO NOTHING;
    END LOOP;
  END IF;
END;

-- ── B13. notifications (4, broadcast) ─────────────────────────────
-- user_id NULL = tenant broadcast, visible to every member
-- (notification_models.dart isBroadcast); no auth user needed.
-- read_at stays NULL (server freezes it for broadcast rows).
-- Types from NotificationType; channel 'in_app'.
DECLARE
  b_dummy int;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.notifications
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.notifications
      (tenant_id, user_id, type, title, title_urdu, body, body_urdu,
       data, channel, read_at, is_demo)
    VALUES
      (p_tenant_id, NULL, 'announcement_posted',
       'New announcement', 'نیا اعلان',
       'Admissions are open for the new academic year.',
       'نئے تعلیمی سال کے داخلے جاری ہیں۔',
       '{}'::jsonb, 'in_app', NULL, true),
      (p_tenant_id, NULL, 'fee_invoice_created',
       'Monthly fee due', 'ماہانہ فیس واجب الادا',
       'This month''s fee invoices have been issued.',
       'اس ماہ کی فیس کے بل جاری کر دیے گئے ہیں۔',
       '{}'::jsonb, 'in_app', NULL, true),
      (p_tenant_id, NULL, 'payment_received',
       'Fee payment received', 'فیس وصول ہو گئی',
       'Fee payments were received today.',
       'آج فیس کی وصولی ہوئی ہے۔',
       '{}'::jsonb, 'in_app', NULL, true),
      (p_tenant_id, NULL, 'result_published',
       'Exam result published', 'امتحانی نتیجہ جاری',
       'Monthly exam results are now available.',
       'ماہانہ امتحان کا نتیجہ جاری کر دیا گیا ہے۔',
       '{}'::jsonb, 'in_app', NULL, true);
  END IF;
END;

-- ── B14. discounts (2) + scholarships (2) ─────────────────────────
-- Already is_demo tables, previously unseeded. Discounts are
-- student-level (invoice_id NULL) so applying them cannot recompute
-- a demo invoice's totals; draft → applied like real usage
-- (applied rows are immutable — demo_remove already disables
-- trg_discounts_guard_immutable). value is percent for
-- 'percentage', rupees for 'fixed'.
DECLARE
  b_discounts uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid()];
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.discounts
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.discounts
      (id, tenant_id, student_id, invoice_id, discount_type, value,
       reason, status, is_demo)
    VALUES
      (b_discounts[1], p_tenant_id, student_ids[9], NULL,
       'percentage', 50, 'یتیم طالب علم — نصف فیس معاف', 'draft', true),
      (b_discounts[2], p_tenant_id, student_ids[10], NULL,
       'fixed', 200, 'بھائی بہن رعایت', 'draft', true);
    UPDATE public.discounts
       SET status = 'applied', applied_at = now()
     WHERE id = ANY (b_discounts) AND status = 'draft';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.scholarships
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    INSERT INTO public.scholarships
      (tenant_id, student_id, name, discount_percent, start_date,
       end_date, status, is_demo)
    VALUES
      (p_tenant_id, student_ids[9], 'یتیم طالب علم وظیفہ', 50,
       CURRENT_DATE - 60, CURRENT_DATE + 300, 'active', true),
      (p_tenant_id, student_ids[4], 'حافظِ قرآن وظیفہ', 25,
       CURRENT_DATE - 60, CURRENT_DATE + 300, 'active', true);
  END IF;
END;

-- ── B15. refunds (1, draft) ───────────────────────────────────────
-- One draft refund against an existing demo payment, so the refunds
-- list is not empty. Deliberately NOT posted: posting would write a
-- ledger row and claw back the invoice's amount_paid. Draft shows
-- in the finance list with no ledger side effects. Skipped silently
-- if no demo payment exists (top-up on a partial install).
DECLARE
  b_payment record;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.refunds
                  WHERE tenant_id = p_tenant_id AND is_demo = true) THEN
    SELECT id, student_id INTO b_payment
      FROM public.payments
     WHERE tenant_id = p_tenant_id AND is_demo = true
       AND status = 'posted'
     ORDER BY payment_date, receipt_number
     LIMIT 1;
    IF FOUND THEN
      INSERT INTO public.refunds
        (tenant_id, payment_id, student_id, amount, reason,
         refund_date, status, is_demo)
      VALUES
        (p_tenant_id, b_payment.id, b_payment.student_id, 100,
         'زائد ادائیگی کی واپسی', CURRENT_DATE - 1, 'draft', true);
    END IF;
  END IF;
END;

-- ── B16. Deliberately NOT seeded ──────────────────────────────────
-- payment_allocations: auto-created by finance_post_payment (034)
--   when a payment with invoice_id posts — the existing seed's 4
--   payments already produce 4 allocations. Manual inserts would
--   double-count invoice amount_paid. No is_demo column; removal
--   rides the payments FK cascade (guard already disabled there).
-- finance_transactions: legacy flat log, replaced by
--   invoices/payments/income/expenses + transactions ledger
--   (finance.dart header). No client screen reads or writes it;
--   seeding it would show nowhere and risk double-counting.

  -- ══ 091 module sections (academic) ══
-- ════════════════════════════════════════════════════════════════════
-- Fragment A (academic) — paste inside demo_install AFTER the existing
-- seed (darjas/classes/students/staff). Assumes 091 has added
-- is_demo boolean NOT NULL DEFAULT false to every table below that
-- lacked it, and that student_ids[1..12], v_classes[1..4],
-- v_darjas[1..3], staff_ids[1..4] are populated (fresh install AND
-- top-up path alike).
-- Every section is top-up idempotent: it inserts only when no demo
-- rows for that table+tenant exist yet (exams/announcements use a
-- name/title guard instead, because the old seed already created
-- demo rows there). Dates are relative to CURRENT_DATE; school days
-- exclude Friday (ISO dow 5).
-- ════════════════════════════════════════════════════════════════════
DECLARE
  a_owner uuid;          -- tenant owner/admin auth user (see notes)
  a_owner_profile uuid;  -- same id, verified present in profiles
  a_days date[];         -- last 6 school days, oldest first
  a_timing_default uuid;
  a_timing_asr uuid;
  a_past_exam uuid;
  a_i int;
  a_d int;
  a_s int;
BEGIN
  -- Owner/admin lookup: teacher_class_assignments.teacher_user_id and
  -- student_guardians.guardian_user_id FK auth.users, attendance.
  -- teacher_id FK profiles — demo staff rows have no auth user, so
  -- these three can only point at a real tenant user. The owner is
  -- the one person guaranteed to exist and to be looking at the demo.
  SELECT tm.user_id INTO a_owner
    FROM public.tenant_memberships tm
   WHERE tm.tenant_id = p_tenant_id AND tm.is_active
   ORDER BY CASE tm.role WHEN 'tenant_owner' THEN 0
                         WHEN 'tenant_admin' THEN 1
                         WHEN 'principal' THEN 2 ELSE 3 END,
            tm.joined_at
   LIMIT 1;
  SELECT p.id INTO a_owner_profile FROM public.profiles p WHERE p.id = a_owner;

  SELECT array_agg(d ORDER BY d) INTO a_days FROM (
    SELECT (CURRENT_DATE - g)::date AS d
      FROM generate_series(0, 13) AS g
     WHERE extract(isodow FROM CURRENT_DATE - g) <> 5
     ORDER BY d DESC LIMIT 6
  ) s;

  -- ── A1. attendance_timings ──────────────────────────────────────
  -- Every tenant already has the provisioned default register
  -- «روزانہ» (068 backfill + provisioning trigger) and a partial
  -- unique index allows only ONE default, so demo adds a second,
  -- non-default register «عصر» only. If the tenant already runs a
  -- real active «عصر» register, reuse it for the demo marks (the
  -- timing row itself is then real and must NOT be demo-deleted).
  SELECT t.id INTO a_timing_default FROM public.attendance_timings t
   WHERE t.tenant_id = p_tenant_id AND t.is_default AND t.is_active
   LIMIT 1;
  SELECT t.id INTO a_timing_asr FROM public.attendance_timings t
   WHERE t.tenant_id = p_tenant_id AND t.is_active
     AND lower(btrim(t.name_urdu)) = 'عصر'
   LIMIT 1;
  IF a_timing_asr IS NULL
     AND NOT EXISTS (SELECT 1 FROM public.attendance_timings
                      WHERE tenant_id = p_tenant_id AND is_demo) THEN
    INSERT INTO public.attendance_timings
      (tenant_id, name_urdu, name_en, sort_order, is_active, is_default, is_demo)
    VALUES (p_tenant_id, 'عصر', 'Asr', 1, true, false, true)
    RETURNING id INTO a_timing_asr;
  END IF;

  -- ── A2. attendance ──────────────────────────────────────────────
  -- teacher_id is NOT NULL FK profiles(id); client stamps the
  -- signed-in user's id. Skipped entirely if the owner has no
  -- profile row (cannot fabricate one: profiles.id FK auth.users).
  -- Default register: 12 students x 6 school days = 72.
  -- عصر register:    12 students x last 3 school days = 36.
  IF a_owner_profile IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.attendance
                      WHERE tenant_id = p_tenant_id AND is_demo) THEN
    FOR a_d IN 1..6 LOOP
      FOR a_i IN 1..12 LOOP
        INSERT INTO public.attendance
          (tenant_id, student_id, class_id, teacher_id, date, status, note,
           timing_id, is_demo)
        VALUES
          (p_tenant_id, student_ids[a_i], v_classes[((a_i - 1) % 4) + 1],
           a_owner_profile, a_days[a_d],
           CASE WHEN (a_i + a_d) % 11 = 0 THEN 'absent'
                WHEN (a_i + a_d) % 7 = 0 THEN 'late'
                WHEN (a_i + 2 * a_d) % 13 = 0 THEN 'leave'
                ELSE 'present' END,
           CASE WHEN (a_i + a_d) % 11 = 0 THEN 'بغیر اطلاع غیر حاضر'
                WHEN (a_i + 2 * a_d) % 13 = 0 THEN 'گھریلو مصروفیت کی وجہ سے رخصت'
                ELSE NULL END,
           a_timing_default, true)
        ON CONFLICT DO NOTHING;
      END LOOP;
    END LOOP;
    IF a_timing_asr IS NOT NULL THEN
      FOR a_d IN 4..6 LOOP
        FOR a_i IN 1..12 LOOP
          INSERT INTO public.attendance
            (tenant_id, student_id, class_id, teacher_id, date, status,
             timing_id, is_demo)
          VALUES
            (p_tenant_id, student_ids[a_i], v_classes[((a_i - 1) % 4) + 1],
             a_owner_profile, a_days[a_d],
             CASE WHEN (a_i + a_d) % 9 = 0 THEN 'absent'
                  WHEN (a_i + a_d) % 5 = 0 THEN 'late'
                  ELSE 'present' END,
             a_timing_asr, true)
          ON CONFLICT DO NOTHING;
        END LOOP;
      END LOOP;
    END IF;
  END IF;

  -- ── A3. darja_sections ──────────────────────────────────────────
  -- teacher_id FK profiles (client model comment wrongly says staff);
  -- left NULL rather than attributing sections to the owner.
  IF NOT EXISTS (SELECT 1 FROM public.darja_sections
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    INSERT INTO public.darja_sections
      (tenant_id, darja_id, name_urdu, teacher_id, capacity, is_active, is_demo)
    VALUES
      (p_tenant_id, v_darjas[1], 'الف', NULL, 30, true, true),
      (p_tenant_id, v_darjas[1], 'ب',   NULL, 30, true, true),
      (p_tenant_id, v_darjas[2], 'الف', NULL, 25, true, true),
      (p_tenant_id, v_darjas[3], 'الف', NULL, 35, true, true);
  END IF;

  -- ── A4. teacher_class_assignments ───────────────────────────────
  -- teacher_user_id FK auth.users: cannot use staff_ids. Assigning
  -- the owner makes the teacher portal/pickers show demo classes to
  -- the person evaluating the demo. Skipped if no owner membership.
  IF a_owner IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.teacher_class_assignments
                      WHERE tenant_id = p_tenant_id AND is_demo) THEN
    INSERT INTO public.teacher_class_assignments
      (tenant_id, teacher_user_id, class_id, subject, academic_year,
       is_active, is_demo)
    VALUES
      (p_tenant_id, a_owner, v_classes[1], 'ناظرہ', '2026-27', true, true),
      (p_tenant_id, a_owner, v_classes[2], 'ناظرہ', '2026-27', true, true),
      (p_tenant_id, a_owner, v_classes[3], 'حفظ',   '2026-27', true, true),
      (p_tenant_id, a_owner, v_classes[4], 'اردو',  '2026-27', true, true)
    ON CONFLICT DO NOTHING;
  END IF;

  -- ── A5. student_guardians ───────────────────────────────────────
  -- guardian_user_id FK auth.users. Owner linked as guardian of the
  -- first 3 demo students so the parent portal has demo children.
  IF a_owner IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM public.student_guardians
                      WHERE tenant_id = p_tenant_id AND is_demo) THEN
    INSERT INTO public.student_guardians
      (tenant_id, student_id, guardian_user_id, relationship, is_primary, is_demo)
    VALUES
      (p_tenant_id, student_ids[1], a_owner, 'guardian', true, true),
      (p_tenant_id, student_ids[2], a_owner, 'guardian', true, true),
      (p_tenant_id, student_ids[3], a_owner, 'guardian', true, true)
    ON CONFLICT DO NOTHING;
  END IF;

  -- ── A6. exams + results ─────────────────────────────────────────
  -- Old seed already inserted one demo exam (upcoming, c1, draft),
  -- so guard by name. New exams MUST insert as 'draft'
  -- (trg_exams_status_guard, 058) and draft->published requires
  -- results.publish for auth.uid() — null under service_role — so
  -- publishing the past exam needs the same disable-trigger
  -- exception demo_install already uses for finance guards.
  -- Past exam is class_id NULL (whole madrasa) so all 12 students
  -- legitimately have marks; total 500 = 5 subjects x 100.
  SELECT e.id INTO a_past_exam FROM public.exams e
   WHERE e.tenant_id = p_tenant_id AND e.is_demo
     AND e.name = 'ششماہی امتحان — تمام جماعتیں'
   LIMIT 1;
  IF a_past_exam IS NULL THEN
    INSERT INTO public.exams
      (tenant_id, name, class_id, exam_date, total_marks, status, is_demo)
    VALUES
      (p_tenant_id, 'ششماہی امتحان — تمام جماعتیں', NULL,
       CURRENT_DATE - 20, 500, 'draft', true)
    RETURNING id INTO a_past_exam;
    ALTER TABLE public.exams DISABLE TRIGGER trg_exams_status_guard;
    UPDATE public.exams SET status = 'published' WHERE id = a_past_exam;
    ALTER TABLE public.exams ENABLE TRIGGER trg_exams_status_guard;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.exams
                  WHERE tenant_id = p_tenant_id AND is_demo
                    AND name = 'ماہانہ امتحان — حفظ') THEN
    INSERT INTO public.exams
      (tenant_id, name, class_id, exam_date, total_marks, status, is_demo)
    VALUES
      (p_tenant_id, 'ماہانہ امتحان — حفظ', v_classes[3],
       CURRENT_DATE + 14, 100, 'draft', true);
  END IF;
  -- 12 students x 5 subjects = 60 rows, marks 55..97 deterministic.
  IF NOT EXISTS (SELECT 1 FROM public.results
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    FOR a_i IN 1..12 LOOP
      FOR a_s IN 1..5 LOOP
        INSERT INTO public.results
          (tenant_id, exam_id, student_id, subject, marks_obtained,
           total_marks, is_demo)
        VALUES
          (p_tenant_id, a_past_exam, student_ids[a_i],
           (ARRAY['قرآن','اردو','عربی','ریاضی','اسلامیات'])[a_s],
           55 + ((a_i * 7 + a_s * 13) % 43), 100, true)
        ON CONFLICT DO NOTHING;
      END LOOP;
    END LOOP;
  END IF;

  -- ── A7. hifz_daily_records + student_hifz_progress ──────────────
  -- Hifz class c3 roster = students 3,7,11 (track hifz);
  -- Nazra class c1 roster = 1,5,9 (track nazira). Last 5 school
  -- days each = 30 records; one progress row per student = 6.
  -- recorded_by left NULL (no FK, client stamps auth uid).
  IF NOT EXISTS (SELECT 1 FROM public.hifz_daily_records
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    FOR a_d IN 2..6 LOOP
      FOREACH a_i IN ARRAY ARRAY[3, 7, 11] LOOP
        INSERT INTO public.hifz_daily_records
          (tenant_id, student_id, record_date, track,
           sabaq_para, sabaq_surah, sabaq_from_ayah, sabaq_to_ayah,
           sabaq_mistakes, sabaq_grade,
           sabqi_para, sabqi_mistakes, sabqi_grade,
           manzil_para, manzil_mistakes, manzil_grade,
           listener_name, notes, is_demo)
        VALUES
          (p_tenant_id, student_ids[a_i], a_days[a_d], 'hifz',
           1 + ((a_i + a_d) % 10), 2 + ((a_i + a_d) % 20),
           1 + (a_d * 3), 8 + (a_d * 3),
           (a_i + a_d) % 4,
           (ARRAY['excellent','good','good','fair'])[1 + ((a_i + a_d) % 4)],
           1 + ((a_i + a_d + 5) % 10), (a_i * a_d) % 3, 'good',
           1 + ((a_i + a_d + 2) % 8), (a_i + a_d) % 3, 'excellent',
           'مولانا عبدالرحمن',
           CASE WHEN (a_i + a_d) % 4 = 3 THEN 'سبق میں مزید محنت درکار ہے'
                ELSE 'سبق اچھا سنایا' END, true)
        ON CONFLICT DO NOTHING;
      END LOOP;
      FOREACH a_i IN ARRAY ARRAY[1, 5, 9] LOOP
        INSERT INTO public.hifz_daily_records
          (tenant_id, student_id, record_date, track,
           sabaq_para, sabaq_from_ayah, sabaq_to_ayah,
           sabaq_mistakes, sabaq_grade, listener_name, is_demo)
        VALUES
          (p_tenant_id, student_ids[a_i], a_days[a_d], 'nazira',
           1 + ((a_i + a_d) % 5), 1 + (a_d * 2), 6 + (a_d * 2),
           (a_i + a_d) % 5,
           (ARRAY['good','excellent','fair','good'])[1 + ((a_i + a_d) % 4)],
           'قاری محمد یوسف', true)
        ON CONFLICT DO NOTHING;
      END LOOP;
    END LOOP;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.student_hifz_progress
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    INSERT INTO public.student_hifz_progress
      (tenant_id, student_id, track, current_para, completed_paras,
       started_on, target_date, is_demo)
    VALUES
      (p_tenant_id, student_ids[3],  'hifz',   12, 11, CURRENT_DATE - 300, CURRENT_DATE + 240, true),
      (p_tenant_id, student_ids[7],  'hifz',   8,  7,  CURRENT_DATE - 210, CURRENT_DATE + 300, true),
      (p_tenant_id, student_ids[11], 'hifz',   16, 15, CURRENT_DATE - 420, CURRENT_DATE + 180, true),
      (p_tenant_id, student_ids[1],  'nazira', 4,  3,  CURRENT_DATE - 90,  CURRENT_DATE + 150, true),
      (p_tenant_id, student_ids[5],  'nazira', 3,  2,  CURRENT_DATE - 75,  CURRENT_DATE + 180, true),
      (p_tenant_id, student_ids[9],  'nazira', 6,  5,  CURRENT_DATE - 120, CURRENT_DATE + 120, true)
    ON CONFLICT DO NOTHING;
  END IF;

  -- ── A8. namaz_daily_records ─────────────────────────────────────
  -- 12 students x last 3 school days = 36. Mostly masjid, fajr
  -- occasionally home/qada, one missed pattern.
  IF NOT EXISTS (SELECT 1 FROM public.namaz_daily_records
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    FOR a_d IN 4..6 LOOP
      FOR a_i IN 1..12 LOOP
        INSERT INTO public.namaz_daily_records
          (tenant_id, student_id, record_date, fajr, dhuhr, asr, maghrib,
           isha, sunnah_done, nawafil_done, is_demo)
        VALUES
          (p_tenant_id, student_ids[a_i], a_days[a_d],
           CASE WHEN (a_i + a_d) % 8 = 0 THEN 'qada'
                WHEN (a_i + a_d) % 4 = 0 THEN 'home' ELSE 'masjid' END,
           'masjid',
           CASE WHEN (a_i * a_d) % 9 = 0 THEN 'home' ELSE 'masjid' END,
           'masjid',
           CASE WHEN (a_i + a_d) % 10 = 0 THEN 'missed' ELSE 'masjid' END,
           (a_i + a_d) % 3 <> 0, (a_i + a_d) % 4 = 0, true)
        ON CONFLICT DO NOTHING;
      END LOOP;
    END LOOP;
  END IF;

  -- ── A9. tarbiyat_daily_records ──────────────────────────────────
  -- 12 students x last 3 school days = 36, scores 3..5.
  IF NOT EXISTS (SELECT 1 FROM public.tarbiyat_daily_records
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    FOR a_d IN 4..6 LOOP
      FOR a_i IN 1..12 LOOP
        INSERT INTO public.tarbiyat_daily_records
          (tenant_id, student_id, record_date, akhlaq, aadab, routine,
           activities, goal, notes, is_demo)
        VALUES
          (p_tenant_id, student_ids[a_i], a_days[a_d],
           3 + ((a_i + a_d) % 3), 3 + ((a_i * 2 + a_d) % 3),
           3 + ((a_i + a_d * 2) % 3),
           (ARRAY['صفائی مہم میں حصہ لیا','ساتھی کی مدد کی',
                  'کھیل کے مقابلے میں حصہ لیا','کتاب خانے سے کتاب پڑھی'])
             [1 + ((a_i + a_d) % 4)],
           (ARRAY['فجر کی نماز مسجد میں ادا کرنا','روزانہ ایک صفحہ مطالعہ',
                  'اساتذہ کا ادب و احترام','وقت کی پابندی'])
             [1 + ((a_i + a_d) % 4)],
           CASE WHEN (a_i + a_d) % 6 = 0 THEN 'آج رویہ معمول سے بہتر رہا'
                ELSE NULL END, true)
        ON CONFLICT DO NOTHING;
      END LOOP;
    END LOOP;
  END IF;

  -- ── A10. homework + homework_completions ────────────────────────
  -- 4 assignments. Completions only for that class's roster
  -- (c1: 1,5,9 / c3: 3,7,11 / c4: 4,8,12); the overdue one is fully
  -- marked, current ones leave one student unmarked (no row =
  -- not marked yet, per client model). created_by/marked_by NULL.
  DECLARE
    a_hw1 uuid := gen_random_uuid();
    a_hw2 uuid := gen_random_uuid();
    a_hw3 uuid := gen_random_uuid();
    a_hw4 uuid := gen_random_uuid();
  BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.homework
                    WHERE tenant_id = p_tenant_id AND is_demo) THEN
      INSERT INTO public.homework
        (id, tenant_id, class_id, subject, title, description,
         assigned_on, due_on, is_demo)
      VALUES
        (a_hw1, p_tenant_id, v_classes[1], 'ناظرہ',
         'پارہ نمبر ۳ کی تلاوت', 'صفحہ ۴۵ تا ۵۰ گھر پر تلاوت کر کے آئیں',
         CURRENT_DATE - 1, CURRENT_DATE + 1, true),
        (a_hw2, p_tenant_id, v_classes[3], 'حفظ',
         'سبق کی دہرائی', 'آج کا سبق پانچ مرتبہ دہرا کر سنائیں',
         CURRENT_DATE - 1, CURRENT_DATE + 1, true),
        (a_hw3, p_tenant_id, v_classes[4], 'اردو',
         'مضمون: میرا مدرسہ', 'دس سطروں کا مضمون خوش خط لکھ کر لائیں',
         CURRENT_DATE - 4, CURRENT_DATE - 1, true),
        (a_hw4, p_tenant_id, v_classes[4], 'ریاضی',
         'جمع تفریق کی مشق', 'کتاب کے صفحہ ۲۸ کے سوالات حل کریں',
         CURRENT_DATE, CURRENT_DATE + 2, true);
    END IF;
    -- Top-up: homework may already exist from an earlier partial run;
    -- resolve its real ids by title so completions can still be added.
    SELECT id INTO a_hw1 FROM public.homework WHERE tenant_id = p_tenant_id
      AND is_demo AND title = 'پارہ نمبر ۳ کی تلاوت' LIMIT 1;
    SELECT id INTO a_hw2 FROM public.homework WHERE tenant_id = p_tenant_id
      AND is_demo AND title = 'سبق کی دہرائی' LIMIT 1;
    SELECT id INTO a_hw3 FROM public.homework WHERE tenant_id = p_tenant_id
      AND is_demo AND title = 'مضمون: میرا مدرسہ' LIMIT 1;
    SELECT id INTO a_hw4 FROM public.homework WHERE tenant_id = p_tenant_id
      AND is_demo AND title = 'جمع تفریق کی مشق' LIMIT 1;
    IF NOT EXISTS (SELECT 1 FROM public.homework_completions
                    WHERE tenant_id = p_tenant_id AND is_demo) THEN
      INSERT INTO public.homework_completions
        (tenant_id, homework_id, student_id, status, is_demo)
      SELECT p_tenant_id, h.id, student_ids[s.i],
             CASE WHEN (s.i + h.k) % 4 = 0 THEN 'not_done' ELSE 'done' END,
             true
        FROM (VALUES (a_hw1, 1, ARRAY[1, 5]),       -- 9 unmarked
                     (a_hw2, 2, ARRAY[3, 7, 11]),
                     (a_hw3, 3, ARRAY[4, 8, 12]),   -- overdue, all marked
                     (a_hw4, 4, ARRAY[4, 12])) AS h(id, k, roster)  -- 8 unmarked
        JOIN public.homework hw ON hw.id = h.id AND hw.is_demo
        CROSS JOIN LATERAL unnest(h.roster) AS s(i)
      ON CONFLICT DO NOTHING;
    END IF;
  END;

  -- ── A11. timetable_periods + timetable_entries ──────────────────
  -- 6 periods (1 break). Entries: c1 + c3, Sat..Thu (ISO 6,7,1..4,
  -- Friday off), 5 lesson periods = 60 entries. teacher_id FK
  -- staff(id,tenant) — staff_ids[1] nazra, staff_ids[2] hifz.
  -- NOTE: periods are tenant-wide; demo periods appear in every
  -- class's grid until demo_remove deletes them.
  DECLARE
    a_periods uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(),
                              gen_random_uuid(), gen_random_uuid(),
                              gen_random_uuid(), gen_random_uuid()];
    a_wd int;
    a_p int;
  BEGIN
    IF NOT EXISTS (SELECT 1 FROM public.timetable_periods
                    WHERE tenant_id = p_tenant_id AND is_demo) THEN
      INSERT INTO public.timetable_periods
        (id, tenant_id, name, start_time, end_time, sort_order, is_break, is_demo)
      VALUES
        (a_periods[1], p_tenant_id, 'پہلا گھنٹہ',  '08:00', '08:40', 1, false, true),
        (a_periods[2], p_tenant_id, 'دوسرا گھنٹہ', '08:40', '09:20', 2, false, true),
        (a_periods[3], p_tenant_id, 'تیسرا گھنٹہ', '09:20', '10:00', 3, false, true),
        (a_periods[4], p_tenant_id, 'وقفہ',        '10:00', '10:20', 4, true,  true),
        (a_periods[5], p_tenant_id, 'چوتھا گھنٹہ', '10:20', '11:00', 5, false, true),
        (a_periods[6], p_tenant_id, 'پانچواں گھنٹہ','11:00', '11:40', 6, false, true);
    ELSE
      SELECT array_agg(id ORDER BY sort_order) INTO a_periods
        FROM public.timetable_periods
       WHERE tenant_id = p_tenant_id AND is_demo;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM public.timetable_entries
                    WHERE tenant_id = p_tenant_id AND is_demo) THEN
      FOREACH a_wd IN ARRAY ARRAY[6, 7, 1, 2, 3, 4] LOOP
        FOR a_p IN 1..6 LOOP
          CONTINUE WHEN a_p = 4;  -- break
          INSERT INTO public.timetable_entries
            (tenant_id, class_id, period_id, weekday, subject, teacher_id,
             room, is_demo)
          VALUES
            (p_tenant_id, v_classes[1], a_periods[a_p], a_wd,
             (ARRAY['ناظرہ','اردو','ریاضی','ناظرہ','اسلامیات','انگریزی'])
               [1 + ((a_wd + a_p) % 6)],
             staff_ids[1], 'کمرہ نمبر ۱', true),
            (p_tenant_id, v_classes[3], a_periods[a_p], a_wd,
             (ARRAY['حفظ','حفظ','تجوید','حفظ','فقہ','حفظ'])
               [1 + ((a_wd + a_p) % 6)],
             staff_ids[2], 'کمرہ نمبر ۳', true)
          ON CONFLICT DO NOTHING;
        END LOOP;
      END LOOP;
    END IF;
  END;

  -- ── A12. academic_holidays + tenant_calendar_settings ───────────
  -- UNIQUE(tenant_id, holiday_date): ON CONFLICT DO NOTHING so a
  -- real holiday on the same date is never overwritten/duplicated.
  IF NOT EXISTS (SELECT 1 FROM public.academic_holidays
                  WHERE tenant_id = p_tenant_id AND is_demo) THEN
    INSERT INTO public.academic_holidays
      (tenant_id, holiday_date, title_urdu, kind, is_demo)
    VALUES
      (p_tenant_id, CURRENT_DATE - 15, 'یومِ تعطیل — مرمتِ عمارت', 'holiday', true),
      (p_tenant_id, CURRENT_DATE + 12, 'سالانہ جلسہ دستار بندی', 'event', true),
      (p_tenant_id, CURRENT_DATE + 25, 'ششماہی امتحان کا آغاز', 'exam', true)
    ON CONFLICT DO NOTHING;
  END IF;
  -- Settings is a singleton (PK tenant_id) and 068 provisioning
  -- already created a row for every tenant, so this normally
  -- inserts NOTHING. Never UPDATE the real row with demo values:
  -- demo_remove could not restore the tenant's own settings.
  INSERT INTO public.tenant_calendar_settings
    (tenant_id, weekly_off_days, session_name, session_start, session_end,
     is_demo)
  SELECT p_tenant_id, ARRAY[5], 'تعلیمی سال 2026-27',
         CURRENT_DATE - 90, CURRENT_DATE + 180, true
   WHERE NOT EXISTS (SELECT 1 FROM public.tenant_calendar_settings
                      WHERE tenant_id = p_tenant_id);

  -- ── A13. custom_field_definitions + values ──────────────────────
  -- Values live in students.custom_values / staff.custom_values
  -- jsonb keyed by definition id (074). Definitions lookup-or-insert
  -- so values can be (re)applied on top-up; values are only set
  -- where the key is absent, never overwriting user edits.
  DECLARE
    a_cf_blood uuid;
    a_cf_transport uuid;
    a_cf_emergency uuid;
  BEGIN
    SELECT id INTO a_cf_blood FROM public.custom_field_definitions
     WHERE tenant_id = p_tenant_id AND (is_demo OR is_active) AND entity = 'student'
       AND label_urdu = 'خون کا گروپ' ORDER BY is_demo DESC LIMIT 1;
    IF a_cf_blood IS NULL THEN
      INSERT INTO public.custom_field_definitions
        (tenant_id, entity, label_urdu, label_english, field_type, options,
         is_required, sort_order, is_active, is_demo)
      VALUES
        (p_tenant_id, 'student', 'خون کا گروپ', 'Blood Group', 'select',
         '["A+","A-","B+","B-","O+","O-","AB+","AB-"]'::jsonb,
         false, 1, true, true)
      RETURNING id INTO a_cf_blood;
    END IF;
    SELECT id INTO a_cf_transport FROM public.custom_field_definitions
     WHERE tenant_id = p_tenant_id AND (is_demo OR is_active) AND entity = 'student'
       AND label_urdu = 'مدرسے کی ٹرانسپورٹ' ORDER BY is_demo DESC LIMIT 1;
    IF a_cf_transport IS NULL THEN
      INSERT INTO public.custom_field_definitions
        (tenant_id, entity, label_urdu, label_english, field_type, options,
         is_required, sort_order, is_active, is_demo)
      VALUES
        (p_tenant_id, 'student', 'مدرسے کی ٹرانسپورٹ', 'Uses Transport',
         'yes_no', '[]'::jsonb, false, 2, true, true)
      RETURNING id INTO a_cf_transport;
    END IF;
    SELECT id INTO a_cf_emergency FROM public.custom_field_definitions
     WHERE tenant_id = p_tenant_id AND (is_demo OR is_active) AND entity = 'staff'
       AND label_urdu = 'ہنگامی رابطہ نمبر' ORDER BY is_demo DESC LIMIT 1;
    IF a_cf_emergency IS NULL THEN
      INSERT INTO public.custom_field_definitions
        (tenant_id, entity, label_urdu, label_english, field_type, options,
         is_required, sort_order, is_active, is_demo)
      VALUES
        (p_tenant_id, 'staff', 'ہنگامی رابطہ نمبر', 'Emergency Contact',
         'text', '[]'::jsonb, false, 1, true, true)
      RETURNING id INTO a_cf_emergency;
    END IF;

    FOR a_i IN 1..12 LOOP
      UPDATE public.students
         SET custom_values = custom_values
               || jsonb_build_object(
                    a_cf_blood::text,
                    (ARRAY['B+','O+','A+','B+','O-','A-',
                           'AB+','B-','O+','A+','B+','O+'])[a_i],
                    a_cf_transport::text, (a_i % 3 <> 0))
       WHERE id = student_ids[a_i] AND tenant_id = p_tenant_id AND is_demo
         AND NOT (custom_values ? a_cf_blood::text);
    END LOOP;
    FOR a_i IN 1..4 LOOP
      UPDATE public.staff
         SET custom_values = custom_values
               || jsonb_build_object(a_cf_emergency::text,
                                     '0302-400000' || a_i::text)
       WHERE id = staff_ids[a_i] AND tenant_id = p_tenant_id AND is_demo
         AND NOT (custom_values ? a_cf_emergency::text);
    END LOOP;
  END;

  -- ── A14. announcements: pinned / scheduled / targeted variants ──
  -- Old seed has 2 demo announcements, so guard by title. Both
  -- target (all/teachers/parents/students/specific) and legacy
  -- target_role (all/teacher/parent/admin) are set consistently;
  -- posted_by/posted_by_user_id FK profiles — left NULL,
  -- posted_by_name carries the display name.
  IF NOT EXISTS (SELECT 1 FROM public.announcements
                  WHERE tenant_id = p_tenant_id AND is_demo
                    AND title = 'اہم اطلاع — اوقاتِ مدرسہ') THEN
    INSERT INTO public.announcements
      (tenant_id, title, body, target, target_role, posted_by_name,
       is_pinned, is_active, is_demo)
    VALUES
      (p_tenant_id, 'اہم اطلاع — اوقاتِ مدرسہ',
       'موسم کی تبدیلی کے باعث مدرسے کے اوقات صبح آٹھ بجے سے دوپہر بارہ بجے تک ہوں گے۔ تمام طلبہ وقت کی پابندی کریں۔',
       'all', 'all', 'مہتمم صاحب', true, true, true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.announcements
                  WHERE tenant_id = p_tenant_id AND is_demo
                    AND title = 'والدین کے لیے اطلاع — ماہانہ ملاقات') THEN
    INSERT INTO public.announcements
      (tenant_id, title, body, target, target_role, posted_by_name,
       is_pinned, scheduled_at, is_active, is_demo)
    VALUES
      (p_tenant_id, 'والدین کے لیے اطلاع — ماہانہ ملاقات',
       'محترم والدین سے گزارش ہے کہ اس ماہ کی ملاقات جمعہ کے روز نمازِ جمعہ کے بعد ہوگی۔ اپنے بچے کی کارکردگی جاننے کے لیے تشریف لائیں۔',
       'parents', 'parent', 'دفتر مدرسہ', false,
       now() + interval '2 days', true, true);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.announcements
                  WHERE tenant_id = p_tenant_id AND is_demo
                    AND title = 'اساتذہ کے لیے اطلاع — ماہانہ اجلاس') THEN
    INSERT INTO public.announcements
      (tenant_id, title, body, target, target_role, posted_by_name,
       is_pinned, is_active, is_demo)
    VALUES
      (p_tenant_id, 'اساتذہ کے لیے اطلاع — ماہانہ اجلاس',
       'تمام اساتذہ کرام سے گزارش ہے کہ ماہانہ اجلاس پیر کے روز تدریس کے بعد دفتر میں ہوگا۔ حاضری رجسٹر ساتھ لائیں۔',
       'teachers', 'teacher', 'مہتمم صاحب', false, true, true);
  END IF;
END;

  -- Flag auto-created ledger transactions that stem from demo rows.
  -- The immutability guard blocks UPDATE on posted transactions; demo
  -- install is the one legitimate exception — disable inside this
  -- transaction, re-enable before return (rollback restores on failure).
  ALTER TABLE public.transactions DISABLE TRIGGER trg_transactions_guard_immutable;
  UPDATE public.transactions t SET is_demo = true
   WHERE t.tenant_id = p_tenant_id AND t.is_demo = false AND (
     EXISTS (SELECT 1 FROM public.payments p
              WHERE p.id = t.reference_id AND p.tenant_id = p_tenant_id AND p.is_demo = true)
     OR EXISTS (SELECT 1 FROM public.income i
              WHERE i.id = t.reference_id AND i.tenant_id = p_tenant_id AND i.is_demo = true)
     OR EXISTS (SELECT 1 FROM public.expenses e
              WHERE e.id = t.reference_id AND e.tenant_id = p_tenant_id AND e.is_demo = true)
   );
  ALTER TABLE public.transactions ENABLE TRIGGER trg_transactions_guard_immutable;

  RETURN jsonb_build_object(
    'installed', true,
    'counts', public.demo_status(p_tenant_id)
  );
END $$;

REVOKE ALL ON FUNCTION public.demo_install(uuid) FROM PUBLIC, anon, authenticated;

INSERT INTO public.schema_migrations(version)
VALUES ('092_demo_install_conflict_safe') ON CONFLICT DO NOTHING;
