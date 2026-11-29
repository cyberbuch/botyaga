"use client";

import { useRef, useState } from "react";
import { RequireAuth } from "../../components/RequireAuth";
import { CrudPage, CrudConfig } from "../../components/CrudPage";
import { useAuth } from "../../components/AuthProvider";
import { useI18n } from "../../components/I18nProvider";
import { api, setActiveCompany, downloadFile } from "../../lib/api";

const config: CrudConfig = {
  endpoint: "/v1/companies",
  titleKey: "companies.title",
  fields: [
    { name: "name", labelKey: "companies.name", type: "text", required: true },
    { name: "name_en", labelKey: "companies.name_en", type: "text" },
    { name: "eik", labelKey: "companies.eik", type: "text", required: true },
    { name: "vat_number", labelKey: "companies.vat_number", type: "text" },
    { name: "is_vat_registered", labelKey: "companies.is_vat_registered", type: "checkbox" },
    {
      name: "vat_period",
      labelKey: "companies.vat_period",
      type: "select",
      default: "monthly",
      options: [
        { value: "monthly", labelKey: "companies.vat_period.monthly" },
        { value: "quarterly", labelKey: "companies.vat_period.quarterly" },
      ],
    },
    {
      name: "currency",
      labelKey: "companies.currency",
      type: "select",
      default: "EUR",
      options: [
        { value: "EUR", labelKey: "companies.currency.EUR" },
        { value: "BGN", labelKey: "companies.currency.BGN" },
        { value: "USD", labelKey: "companies.currency.USD" },
      ],
    },
    { name: "address", labelKey: "companies.address", type: "text" },
    { name: "address_en", labelKey: "companies.address_en", type: "text" },
    { name: "city", labelKey: "companies.city", type: "text" },
    { name: "post_code", labelKey: "companies.post_code", type: "text" },
    { name: "phone", labelKey: "companies.phone", type: "text" },
    { name: "email", labelKey: "companies.email", type: "text" },
    { name: "website", labelKey: "companies.website", type: "text" },
    { name: "mol", labelKey: "companies.mol", type: "text" },
    { name: "manager_eik", labelKey: "companies.manager_eik", type: "text" },
    { name: "accountant_name", labelKey: "companies.accountant_name", type: "text" },
    { name: "accountant_egn", labelKey: "companies.accountant_egn", type: "text" },
    { name: "tax_authority", labelKey: "companies.tax_authority", type: "text" },
    { name: "nap_office", labelKey: "companies.nap_office", type: "text" },
    {
      name: "inventory_valuation_method",
      labelKey: "companies.inventory_valuation_method",
      type: "select",
      default: "WAC",
      options: [
        { value: "WAC", labelKey: "settings.inv.WAC" },
        { value: "FIFO", labelKey: "settings.inv.FIFO" },
        { value: "LIFO", labelKey: "settings.inv.LIFO" },
      ],
    },
    { name: "fiscal_year_start_month", labelKey: "companies.fiscal_year_start_month", type: "number", default: "1" },
  ],
  columns: ["name", "manager", "eik", "city", "is_vat_registered"],
  columnLabelKey: { manager: "companies.manager" },
  columnText: (column, rec) => {
    if (column !== "manager") return null;
    const manager = String(rec.manager_name ?? "").trim();
    if (manager) return manager;
    return String(rec.mol ?? "").trim();
  },
  rowAction: {
    labelKey: "companies.activate",
    onClick: (rec) => {
      const id = Number(rec.id);
      if (id > 0) {
        void setActiveCompany(id).then(() => window.location.reload());
      }
    },
  },
  superadminAction: {
    labelKey: "companies.archive",
    onClick: (rec) => {
      const id = Number(rec.id);
      if (id > 0) {
        void downloadFile(`/v1/companies/${id}/archive`, `firma-${rec.eik || id}.zip`);
      }
    },
  },
};

function ImportArchive() {
  const { isSuperAdmin } = useAuth();
  const { t } = useI18n();
  const inputRef = useRef<HTMLInputElement>(null);
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState("");

  if (!isSuperAdmin) return null;

  const onFile = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (!file) return;
    setBusy(true);
    setMsg("");
    try {
      const b64 = await new Promise<string>((resolve, reject) => {
        const reader = new FileReader();
        reader.onload = () => {
          const s = String(reader.result ?? "");
          const comma = s.indexOf(",");
          resolve(comma >= 0 ? s.slice(comma + 1) : s);
        };
        reader.onerror = () => reject(reader.error);
        reader.readAsDataURL(file);
      });
      await api.post("/v1/companies/import-archive", { content_base64: b64 });
      setMsg(t("companies.import_ok"));
      setTimeout(() => window.location.reload(), 900);
    } catch (err) {
      setMsg(err instanceof Error ? err.message : String(err));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="card card-pad" style={{ marginBottom: 12 }}>
      <div className="form-actions">
        <button type="button" className="btn" disabled={busy} onClick={() => inputRef.current?.click()}>
          {busy ? t("companies.importing") : t("companies.import")}
        </button>
        <input ref={inputRef} type="file" accept=".zip,application/zip" hidden onChange={onFile} />
        {msg && <span className="muted">{msg}</span>}
      </div>
    </div>
  );
}

export default function CompaniesPage() {
  return (
    <RequireAuth>
      <ImportArchive />
      <CrudPage config={config} />
    </RequireAuth>
  );
}
