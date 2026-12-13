# frozen_string_literal: true

class P6InboxController < ApplicationController
  skip_before_action :require_site_account
  before_action -> { require_site_account(redirect_browser: false) }
  before_action :member_only, :no_store

  def count
    render json: { unread: unread_count }
  end

  def index
    scope = Dmail.visible.active
    sent = params[:folder] == "sent"
    scope = sent ? scope.where(from_id: CurrentUser.id) : scope.where(to_id: CurrentUser.id)
    query = params[:q].to_s.strip.first(150)
    if query.present?
      pattern = "%#{Dmail.sanitize_sql_like(query)}%"
      scope = scope.where("dmails.title ILIKE :q OR dmails.body ILIKE :q", q: pattern)
    end
    before = params[:before].to_i
    scope = scope.where(id: ...before) if before.positive?
    rows = scope.includes(:from, :to).order(id: :desc).limit(31).to_a
    render json: {
      messages: rows.first(30).map { |mail| entry(mail, sent ? mail.to : mail.from) },
      next: (p6_inbox_path(folder: sent ? "sent" : "received", q: query.presence, before: rows[29].id) if rows.size > 30),
      unread: unread_count,
    }
  end

  def show
    mail = Dmail.visible.active.includes(:from, :to).find(params[:id])
    render json: entry(mail, mail.from_id == CurrentUser.id ? mail.to : mail.from).merge(
      body: view_context.format_text(mail.body, max_thumbs: 0),
      reply: (new_dmail_path(respond_to_id: mail.id) if mail.from_id != CurrentUser.id),
      read_url: (p6_inbox_read_path(mail.id) unless mail.is_read?),
    )
  end

  def read
    mail = Dmail.visible.active.find(params[:id])
    mail.with_lock { mail.mark_as_read! }
    render json: { unread: unread_count }
  end

  private

  def unread_count
    Dmail.visible.unread.where(to_id: CurrentUser.id).count
  end

  def entry(mail, person)
    { id: mail.id, name: person.pretty_name, avatar: UserAvatarUrlCache.get(person)&.last,
      title: mail.title, date: mail.created_at.iso8601, unread: !mail.is_read?,
      url: p6_inbox_message_path(mail.id), site: dmail_path(mail) }
  end
end
