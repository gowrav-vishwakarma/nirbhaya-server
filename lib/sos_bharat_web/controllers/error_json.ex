defmodule SosBharatWeb.ErrorJSON do
  @moduledoc "Problem+json bodies for errors raised outside controllers. Never leaks stack traces."

  def render(template, _assigns) do
    status = template |> String.split(".") |> hd() |> String.to_integer()

    code =
      Phoenix.Controller.status_message_from_template(template)
      |> String.downcase()
      |> String.replace(" ", "_")

    SosBharatWeb.Problem.body(status, code)
  end
end
