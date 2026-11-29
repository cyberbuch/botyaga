defmodule Botyaga.Translate do
  @moduledoc """
  Превод на български имена на стоки/услуги на английски през Mistral chat.
  Ключът идва от настройките на фирмата (`mistral_api_key`).
  """

  alias Botyaga.{Addr, Mistral}

  def to_english(company_id, text) do
    text = String.trim(text || "")

    cond do
      text == "" ->
        {:error, {422, "текстът е празен"}}

      Addr.mistral_key(company_id) == "" ->
        {:error, {422, "няма Mistral API ключ в настройките на фирмата"}}

      true ->
        body = %{
          model: "mistral-small-2603",
          temperature: 0.1,
          max_tokens: 200,
          messages: [
            %{
              role: "system",
              content:
                "Translate Bulgarian product or service names to English. " <>
                  "Return only the English translation, without quotes or explanation."
            },
            %{role: "user", content: text}
          ]
        }

        case Mistral.post_json(
               "https://api.mistral.ai/v1/chat/completions",
               Addr.mistral_key(company_id),
               body,
               30
             ) do
          {:ok, 200, raw} -> {:ok, clean(chat_content(raw))}
          {:ok, status, _} -> {:error, {502, "Mistral върна статус #{status}"}}
          {:error, _} -> {:error, {502, "Mistral е недостъпен (мрежова грешка)"}}
        end
    end
  end

  defp chat_content(body) do
    case Jason.decode(body) do
      {:ok, doc} -> get_in(doc, ["choices", Access.at(0), "message", "content"]) || ""
      _ -> ""
    end
  end

  defp clean(s), do: s |> String.trim() |> String.trim("\"") |> String.trim()
end
