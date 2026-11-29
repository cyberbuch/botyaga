defmodule Botyaga.Printing.Invoice do
  @moduledoc """
  Block-ове за печат на фактура. Получател и доставчик се разменят при входяща.
  Поддържа втори печат на английски (`lang: "en"`) за ЕС: английски етикети,
  име/адрес на фирмата от EN полетата, имена на продуктите на английски и
  държава в хедъра (по подразбиране България). Порт на `invoice_print.rs#blocks`.
  """

  alias Botyaga.Dec
  alias Botyaga.Printing
  alias Botyaga.Printing.{Load, Words}
  alias Botyaga.Vat

  def build(company_id, id, format, copy, lang \\ "bg") do
    with {:ok, fmt} <- Printing.check_format(format),
         {:ok, doc} <- Load.load(company_id, id),
         {:ok, bytes} <- Printing.render(blocks(doc, copy, lang), fmt) do
      filename = Printing.download_name(doc.inv.number, doc.inv.document_type, fmt)
      {:ok, %{bytes: bytes, filename: filename, format: fmt}}
    end
  end

  def blocks(doc, copy, lang \\ "bg") do
    inv = doc.inv
    outgoing = inv.direction != "in"
    company = Load.party(doc.company)

    company =
      if lang == "en" do
        %{
          company
          | name: or_trim(doc.company[:name_en], company.name),
            address: or_trim(doc.company[:address_en], company.address),
            city: or_trim(doc.company[:city_en], company.city),
            post: or_trim(doc.company[:post_code_en], company.post)
        }
      else
        company
      end

    counterpart = Load.party(doc.counterpart)

    counterpart =
      if counterpart.name == "",
        do: %{counterpart | name: inv.counterpart_name || ""},
        else: counterpart

    recipient = if outgoing, do: counterpart, else: company
    supplier = if outgoing, do: company, else: counterpart
    currency = or_trim(inv.currency, "EUR")
    number = "#{Printing.doc_prefix(inv.document_type)}#{inv.number}"

    out = []

    out =
      if inv.status == "cancelled",
        do: out ++ [{:line, pick(lang, "АНУЛИРАНА", "CANCELLED")}],
        else: out

    head_title =
      if inv.document_type == "09" and String.trim(inv.vat_article || "") != "" do
        art = String.upcase(String.trim(inv.vat_article))
        pick(lang, "ПРОТОКОЛ ПО #{art} ОТ ЗДДС", "PROTOCOL UNDER #{art} OF THE VAT ACT")
      else
        Printing.doc_title(inv.document_type, lang)
      end

    label =
      pick(lang, if(copy, do: "КОПИЕ", else: "ОРИГИНАЛ"), if(copy, do: "COPY", else: "ORIGINAL"))

    out =
      out ++
        [
          {:head, head_title},
          {:line, "( #{label} )"},
          {:line, "#{pick(lang, "№", "No.")} #{number}"}
        ]

    out =
      if String.trim(doc.original_number) != "" do
        txt =
          pick(lang, "Към документ №", "Against document No.") <>
            " #{doc.original_number} / #{Printing.bg_date(doc.original_date)}"

        out ++ [{:line, txt}]
      else
        out
      end

    out =
      if String.trim(inv.issue_date || "") != "",
        do:
          out ++ [{:line, "#{pick(lang, "Дата:", "Date:")} #{Printing.bg_date(inv.issue_date)}"}],
        else: out

    out =
      if String.trim(inv.tax_event_date || "") != "",
        do:
          out ++
            [
              {:line,
               "#{pick(lang, "Дан. дата:", "Tax point date:")} #{Printing.bg_date(inv.tax_event_date)}"}
            ],
        else: out

    out =
      out ++
        [
          {:table, parties(recipient, supplier, lang)},
          {:table, lines(doc, lang)},
          {:totals, totals(inv, currency, lang)}
        ]

    method = String.trim(inv.payment_method || "")
    bank_payment = method == "банков превод" or inv.bank_account_id > 0
    bank_name = or_trim(doc.bank[:name], "")
    bank_iban = String.trim(doc.bank[:iban] || "")
    bank_bic = String.trim(doc.bank[:bic] || "")

    out =
      if bank_payment do
        out ++ [{:line, pick(lang, "Начин: По банкова сметка", "Payment: Bank transfer")}]
      else
        if method != "",
          do: out ++ [{:line, "#{pick(lang, "Начин на плащане:", "Payment method:")} #{method}"}],
          else: out
      end

    out =
      if String.trim(inv.due_date || "") != "",
        do:
          out ++
            [{:line, "#{pick(lang, "Срок:", "Due date:")} #{Printing.bg_date(inv.due_date)}"}],
        else: out

    out =
      if bank_payment do
        bank_lines =
          [
            {"#{pick(lang, "Банка:", "Bank:")} #{bank_name}", bank_name != ""},
            {"IBAN: #{bank_iban}", bank_iban != ""},
            {"BIC: #{bank_bic}", bank_bic != ""}
          ]
          |> Enum.filter(&elem(&1, 1))
          |> Enum.map(&{:line, elem(&1, 0)})

        out ++ bank_lines
      else
        out
      end

    out =
      if String.trim(inv.notes || "") != "",
        do: out ++ [{:line, "#{pick(lang, "Забележка:", "Note:")} #{String.trim(inv.notes)}"}],
        else: out

    out =
      if String.trim(inv.vat_exemption_reason || "") != "" do
        lbl = pick(lang, "Основание за неначисляване на ДДС:", "VAT exemption reason:")
        out ++ [{:line, "#{lbl} #{Vat.Ex.print_label(String.trim(inv.vat_exemption_reason))}"}]
      else
        out
      end

    total = Dec.money(Dec.or0(inv.total_amount))

    out =
      out ++
        [{:line, "#{pick(lang, "Словом:", "In words:")} #{Words.words(total, currency, lang)}"}]

    out ++ [{:table, signatures(recipient, supplier, lang)}]
  end

  defp pick("en", _bg, en), do: en
  defp pick(_lang, bg, _en), do: bg

  defp signatures(rec, sup, lang) do
    received = if rec.contact != "", do: rec.contact <> " ", else: ""
    prepared = if sup.mol != "", do: sup.mol <> " ", else: ""

    [
      [
        "#{pick(lang, "Получил:", "Received by:")} #{received}____________________",
        "#{pick(lang, "Съставил:", "Prepared by:")} #{prepared}____________________"
      ]
    ]
  end

  defp parties(rec, sup, lang) do
    sup_vat = "#{pick(lang, "ДДС №:", "VAT No:")} #{sup.vat}"

    sup_vat =
      if sup.mol != "",
        do: sup_vat <> " · #{pick(lang, "МОЛ:", "MOL:")} " <> sup.mol,
        else: sup_vat

    rows = [
      [pick(lang, "ПОЛУЧАТЕЛ", "CLIENT"), pick(lang, "ДОСТАВЧИК", "SUPPLIER")],
      [rec.name, sup.name],
      [place(rec.address, rec.city), place(sup.address, sup.city)],
      [
        "#{pick(lang, "Държава:", "Country:")} #{Printing.country_name(rec.country, lang)}",
        "#{pick(lang, "Държава:", "Country:")} #{Printing.country_name(sup.country, lang)}"
      ],
      ["#{pick(lang, "ЕИК:", "EIK:")} #{rec.eik}", "#{pick(lang, "ЕИК:", "EIK:")} #{sup.eik}"],
      ["#{pick(lang, "ДДС №:", "VAT No:")} #{rec.vat}", sup_vat]
    ]

    if rec.contact != "",
      do: rows ++ [["#{pick(lang, "Лице за контакт:", "Contact person:")} #{rec.contact}", ""]],
      else: rows
  end

  defp lines(doc, lang) do
    header = [
      "No",
      pick(lang, "Стока / услуга", "Goods / service"),
      pick(lang, "К-во", "Qty"),
      pick(lang, "Мярка", "Unit"),
      pick(lang, "Ед. цена", "Unit price"),
      pick(lang, "ДДС%", "VAT%"),
      pick(lang, "Общо", "Amount")
    ]

    rows =
      doc.lines
      |> Enum.with_index()
      |> Enum.map(fn {line, i} ->
        desc =
          if lang == "en" and String.trim(line[:name_en] || "") != "",
            do: line[:name_en],
            else: line.description || ""

        [
          Integer.to_string(i + 1),
          desc,
          line.quantity || "",
          unit_display(line.unit || "", lang),
          Dec.money(Dec.or0(line.unit_price)),
          line.vat_rate || "",
          Dec.money(Dec.or0(line.net_amount))
        ]
      end)

    [header | rows]
  end

  defp totals(inv, currency, lang) do
    rows = []

    rows =
      if inv.document_type == "07" and String.trim(inv.customs_statistical || "") != "" do
        rows ++
          [
            [
              pick(lang, "Статистическа стойност", "Statistical value"),
              "#{Dec.money(Dec.or0(inv.customs_statistical))} #{currency}"
            ],
            [pick(lang, "Мито", "Duty"), "#{Dec.money(Dec.or0(inv.customs_duty))} #{currency}"]
          ]
      else
        rows
      end

    rows =
      rows ++
        [
          [
            pick(lang, "Данъчна основа", "Tax base"),
            "#{Dec.money(Dec.or0(inv.net_amount))} #{currency}"
          ]
        ]

    rows =
      rows ++ [[pick(lang, "ДДС", "VAT"), "#{Dec.money(Dec.or0(inv.vat_amount))} #{currency}"]]

    rows =
      if Dec.or0(inv.discount_amount) > 0,
        do:
          rows ++
            [
              [
                pick(lang, "Отстъпка", "Discount"),
                "#{Dec.money(Dec.or0(inv.discount_amount))} #{currency}"
              ]
            ],
        else: rows

    rows ++
      [
        [
          pick(lang, "ОБЩО ЗА ПЛАЩАНЕ", "TOTAL DUE"),
          "#{Dec.money(Dec.or0(inv.total_amount))} #{currency}"
        ]
      ]
  end

  defp place(address, city) do
    case {address == "", city == ""} do
      {true, true} -> ""
      {false, true} -> address
      {true, false} -> city
      {false, false} -> "#{address} #{city}"
    end
  end

  defp or_trim(value, fallback) do
    t = String.trim(value || "")
    if t == "", do: fallback, else: t
  end

  def unit_display(code, lang \\ "bg")
  def unit_display(code, "en"), do: en_unit(String.trim(code || ""))
  def unit_display(code, _lang), do: bg_unit(String.trim(code || ""))

  defp bg_unit(u) when u in ["", "C62", "EA", "PCE", "H87", "E48", "NAR"], do: "бр."

  defp bg_unit(code) do
    case code do
      "SET" -> "к-т"
      "PR" -> "чифт"
      "DZN" -> "дуз."
      "GRO" -> "грос"
      "MIL" -> "хил."
      "CEN" -> "стотици"
      "KGM" -> "кг"
      "GRM" -> "г"
      "MGM" -> "мг"
      "TNE" -> "т"
      "DTN" -> "дт"
      "LBR" -> "lb"
      "ONZ" -> "oz"
      "CTM" -> "ct"
      "MTR" -> "м"
      "CMT" -> "см"
      "MMT" -> "мм"
      "KMT" -> "км"
      "DMT" -> "дм"
      "INH" -> "in"
      "FOT" -> "ft"
      "YRD" -> "yd"
      "NMI" -> "nmi"
      "MTK" -> "м²"
      "CMK" -> "см²"
      "MMK" -> "мм²"
      u when u in ["LTR", "LT"] -> "л"
      "MLT" -> "мл"
      "HLT" -> "хл"
      "HUR" -> "час"
      "DAY" -> "ден"
      "MON" -> "месец"
      "WEE" -> "седм."
      "PK" -> "пакет"
      other -> other
    end
  end

  defp en_unit(u) when u in ["", "C62", "EA", "PCE", "H87", "E48", "NAR"], do: "pcs"

  defp en_unit(code) do
    case code do
      "SET" -> "set"
      "PR" -> "pair"
      "DZN" -> "dozen"
      "KGM" -> "kg"
      "GRM" -> "g"
      "MGM" -> "mg"
      "TNE" -> "t"
      "MTR" -> "m"
      "CMT" -> "cm"
      "MMT" -> "mm"
      "KMT" -> "km"
      "MTK" -> "m²"
      "CMK" -> "cm²"
      "MMK" -> "mm²"
      u when u in ["LTR", "LT"] -> "l"
      "MLT" -> "ml"
      "HUR" -> "hour"
      "DAY" -> "day"
      "MON" -> "month"
      "WEE" -> "week"
      "PK" -> "package"
      other -> other
    end
  end
end
