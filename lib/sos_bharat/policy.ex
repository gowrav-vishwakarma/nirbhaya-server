defmodule SosBharat.Policy do
  @moduledoc """
  The single authorisation point. Every controller action and channel join/handle_in calls
  `authorize(action, user, resource)` before acting.

  Returns `:ok`, or `{:error, :not_found}` when the user must not even learn that the resource
  exists, or `{:error, :forbidden}` when they can see it but not do this.
  """
  import Ecto.Query
  alias SosBharat.Repo
  alias SosBharat.Accounts.{Accessory, User}
  alias SosBharat.Commerce.{CatalogItem, CatalogSection, Order, Shop}
  alias SosBharat.Community.{Comment, Post}
  alias SosBharat.Media.Call
  alias SosBharat.Safety.{EmergencyContact, Place, Responder, SosAlert, SosEvent}

  @type result :: :ok | {:error, :forbidden | :not_found}

  @spec authorize(atom(), User.t() | nil, term()) :: result()
  def authorize(action, user, resource \\ nil)

  # Admin permissions (admin API and the admin:sos channel).
  def authorize(:admin, %SosBharat.Admin.AdminUser{status: "active"} = admin, permission)
      when is_binary(permission) do
    if SosBharat.Admin.can?(admin, permission), do: :ok, else: {:error, :forbidden}
  end

  def authorize(:admin, _admin, _permission), do: {:error, :forbidden}

  # Nobody blocked or anonymous passes any user action.
  def authorize(_action, nil, _), do: {:error, :forbidden}
  def authorize(_action, %User{status: "blocked"}, _), do: {:error, :forbidden}

  # ---- owned resources: the owner only, everyone else gets 404
  def authorize(action, %User{id: uid}, %EmergencyContact{user_id: uid})
      when action in [:update_contact, :delete_contact],
      do: :ok

  def authorize(:respond_contact_request, %User{id: uid}, %EmergencyContact{contact_user_id: uid}),
      do: :ok

  def authorize(action, %User{id: uid}, %Place{user_id: uid})
      when action in [:update_place, :delete_place],
      do: :ok

  def authorize(action, %User{id: uid}, %Accessory{user_id: uid})
      when action in [:update_accessory, :delete_accessory],
      do: :ok

  # ---- shops: the owner manages the shop, its sections and items (`shop` preloaded or given)
  def authorize(:manage_shop, %User{id: uid}, %Shop{user_id: uid}), do: :ok

  def authorize(
        :manage_shop,
        %User{id: uid},
        {%Shop{user_id: uid, id: sid}, %CatalogItem{shop_id: sid}}
      ),
      do: :ok

  def authorize(
        :manage_shop,
        %User{id: uid},
        {%Shop{user_id: uid, id: sid}, %CatalogSection{shop_id: sid}}
      ),
      do: :ok

  def authorize(:respond_alert, %User{id: uid}, %SosAlert{recipient_id: uid}), do: :ok

  # ---- SOS events
  def authorize(:view_sos, %User{} = u, %SosEvent{} = e),
    do: if(sos_viewer?(e, u.id), do: :ok, else: {:error, :not_found})

  def authorize(:manage_sos, %User{id: uid}, %SosEvent{user_id: uid}), do: :ok
  def authorize(:manage_sos, %User{} = u, %SosEvent{} = e), do: visible_but_forbidden(e, u)

  # Owner or, for a remote SOS (§8), the trusted contact who raised it.
  def authorize(:coordinate_sos, %User{id: uid}, %SosEvent{user_id: uid}), do: :ok
  def authorize(:coordinate_sos, %User{id: uid}, %SosEvent{raised_by_id: uid}), do: :ok
  def authorize(:coordinate_sos, %User{} = u, %SosEvent{} = e), do: visible_but_forbidden(e, u)

  def authorize(:escalate_sos, %User{id: uid}, %SosEvent{user_id: uid}), do: :ok
  def authorize(:escalate_sos, %User{id: uid}, %SosEvent{raised_by_id: uid}), do: :ok

  def authorize(:escalate_sos, %User{} = u, %SosEvent{} = e) do
    if Repo.exists?(
         from a in SosAlert,
           where: a.sos_event_id == ^e.id and a.recipient_id == ^u.id and a.kind == "contact"
       ),
       do: :ok,
       else: visible_but_forbidden(e, u)
  end

  def authorize(:sos_publish, %User{id: uid}, %SosEvent{user_id: uid}), do: :ok
  def authorize(:sos_publish, %User{} = u, %SosEvent{} = e), do: visible_but_forbidden(e, u)

  # Viewers of the live stream: accepted responders and the owner's contacts.
  def authorize(:sos_view_media, %User{id: uid}, %SosEvent{user_id: uid}), do: :ok

  def authorize(:sos_view_media, %User{} = u, %SosEvent{} = e) do
    accepted? =
      Repo.exists?(
        from a in SosAlert,
          where: a.sos_event_id == ^e.id and a.recipient_id == ^u.id and a.status == "accepted"
      )

    if accepted? or contact?(e.user_id, u.id), do: :ok, else: visible_but_forbidden(e, u)
  end

  def authorize(:responder_location, %User{id: uid}, %SosEvent{id: eid}) do
    if Repo.exists?(from r in Responder, where: r.sos_event_id == ^eid and r.user_id == ^uid),
      do: :ok,
      else: {:error, :forbidden}
  end

  # ---- community
  def authorize(action, %User{id: uid}, %Post{user_id: uid})
      when action in [:update_post, :delete_post],
      do: :ok

  def authorize(action, %User{}, %Post{}) when action in [:update_post, :delete_post],
    do: {:error, :forbidden}

  def authorize(:delete_comment, %User{id: uid}, %Comment{user_id: uid}), do: :ok

  def authorize(:delete_comment, %User{id: uid}, %Comment{post_id: pid}) do
    if Repo.exists?(from p in Post, where: p.id == ^pid and p.user_id == ^uid),
      do: :ok,
      else: {:error, :forbidden}
  end

  # ---- orders: buyer and shop owner only; status rules live in Commerce
  def authorize(action, %User{id: uid}, %Order{buyer_id: b, seller_id: s})
      when action in [:view_order, :update_order] and uid in [b, s],
      do: :ok

  def authorize(:review_order, %User{id: uid}, %Order{buyer_id: uid}), do: :ok

  def authorize(:review_order, %User{id: uid}, %Order{seller_id: uid}), do: {:error, :forbidden}

  def authorize(:use_community, %User{age_group: "under_13"}, _), do: {:error, :forbidden}
  def authorize(:use_community, %User{}, _), do: :ok

  # Posting, commenting and liking: community use, unless a moderator muted them (they can still read).
  def authorize(:contribute, %User{} = u, _) do
    with :ok <- authorize(:use_community, u, nil) do
      if SosBharat.Moderation.muted?(u),
        do:
          {:error,
           {:forbidden, "muted", "A moderator has paused your posting until #{u.muted_until}."}},
        else: :ok
    end
  end

  # ---- calls and channels
  def authorize(action, %User{id: uid}, %Call{caller_id: a, callee_id: b})
      when action in [:join_call, :update_call] and uid in [a, b],
      do: :ok

  def authorize(:join_user_channel, %User{id: uid}, uid), do: :ok

  def authorize(_action, %User{}, _resource), do: {:error, :not_found}

  defp visible_but_forbidden(%SosEvent{} = e, %User{} = u),
    do: if(sos_viewer?(e, u.id), do: {:error, :forbidden}, else: {:error, :not_found})

  @doc "Owner, everyone alerted for this event, and the owner's (non-declined) contacts."
  def sos_viewer?(%SosEvent{user_id: owner}, uid) when owner == uid, do: true
  def sos_viewer?(%SosEvent{raised_by_id: raiser}, uid) when raiser == uid, do: true

  def sos_viewer?(%SosEvent{} = e, uid) do
    Repo.exists?(from a in SosAlert, where: a.sos_event_id == ^e.id and a.recipient_id == ^uid) or
      contact?(e.user_id, uid)
  end

  defp contact?(owner_id, uid) do
    Repo.exists?(
      from c in EmergencyContact,
        where: c.user_id == ^owner_id and c.contact_user_id == ^uid and c.status != "declined"
    )
  end
end
