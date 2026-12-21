defmodule SosBharat.Repo.Migrations.ShopWhatsappOrders do
  @moduledoc """
  docs/api.md §5.1 shop WhatsApp visibility: turning on online orders needs a WhatsApp number and
  a one-time acknowledgement that buyers will see it. New shops start with orders off.
  """
  use Ecto.Migration

  def change do
    alter table(:shops) do
      add :whatsapp_orders_ack_at, :utc_datetime_usec
      modify :accepting_orders, :boolean, default: false, from: {:boolean, default: true}
    end
  end
end
