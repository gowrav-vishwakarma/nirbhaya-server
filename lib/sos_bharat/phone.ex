defmodule SosBharat.Phone do
  @moduledoc """
  Phone numbers are stored in E.164. Indian numbers may be typed as 10 digits, with a leading
  0, or with 91/+91; all become `+91XXXXXXXXXX`. Other countries must be given with `+`.
  """

  @spec normalize(term()) :: {:ok, String.t()} | :error
  def normalize(phone) when is_binary(phone) do
    trimmed = String.trim(phone)
    plus? = String.starts_with?(trimmed, "+")
    digits = String.replace(trimmed, ~r/[\s\-().]/, "")
    digits = String.trim_leading(digits, "+")

    cond do
      not String.match?(digits, ~r/^\d+$/) ->
        :error

      not plus? and String.length(digits) == 10 ->
        india(digits)

      not plus? and String.length(digits) == 11 and String.starts_with?(digits, "0") ->
        india(String.slice(digits, 1, 10))

      String.length(digits) == 12 and String.starts_with?(digits, "91") ->
        india(String.slice(digits, 2, 10))

      plus? and String.length(digits) in 8..15 and not String.starts_with?(digits, "91") ->
        {:ok, "+" <> digits}

      true ->
        :error
    end
  end

  def normalize(_), do: :error

  defp india(<<first, _::binary>> = ten) when first in ?6..?9, do: {:ok, "+91" <> ten}
  defp india(_), do: :error

  @doc "Changeset validator that normalises the field in place."
  def validate(changeset, field) do
    Ecto.Changeset.update_change(changeset, field, fn v ->
      case normalize(v) do
        {:ok, n} -> n
        :error -> {:invalid, v}
      end
    end)
    |> then(fn cs ->
      case Ecto.Changeset.get_change(cs, field) do
        {:invalid, v} ->
          cs
          |> Ecto.Changeset.put_change(field, v)
          |> Ecto.Changeset.add_error(field, "is not a valid phone number")

        _ ->
          cs
      end
    end)
  end

  @doc "Masks a phone number for logs: `+919876543210` → `+91******3210`."
  def mask("+91" <> <<_::binary-size(6), last4::binary-size(4)>>), do: "+91******" <> last4

  def mask(phone) when is_binary(phone) and byte_size(phone) > 4,
    do: String.duplicate("*", byte_size(phone) - 4) <> binary_part(phone, byte_size(phone), -4)

  def mask(_), do: "****"

  @doc "Last 10 digits, for wa.me links and SMS gateways that want national numbers."
  def national("+91" <> ten), do: ten
  def national("+" <> rest), do: rest
  def national(other), do: other
end
