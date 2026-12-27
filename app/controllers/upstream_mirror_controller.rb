# frozen_string_literal: true

class UpstreamMirrorController < ApplicationController
  skip_before_action :require_site_account, only: :media
  before_action -> { require_site_account(redirect_browser: false, public_read: true) }, only: :media
  before_action :require_mirror
  before_action :admin_only, if: :restricted_request?
  before_action :prevent_browser_cache
  before_action :set_scope
  before_action :record_visit, only: %i[index show]

  PAGE_SIZE = 40
  METADATA_MAX_AGE = 20.seconds

  def index
    @query = params[:tags].to_s.strip.first(500)
    before_id = params[:before].to_s.to_i
    @before_id = before_id if before_id.positive?
    @page = params[:page].to_s.to_i.clamp(1, 750)
    @archive = params[:archive] == "1"
    return show_saved(@scope.where.not(cached_at: nil)) if @archive

    page = @before_id ? "b#{@before_id}" : @page
    observed_at = Time.current
    query = @safe_mode ? [@query, "rating:s"].join(" ").strip : @query
    key = [:upstream_mirror, @restricted, @settings&.encrypted_credentials, query, page]
    @posts = Rails.cache.fetch(ActiveSupport::Digest.hexdigest(key.to_json), expires_in: METADATA_MAX_AGE) do
      rows = client.posts(tags: query.presence, page: page, limit: PAGE_SIZE)
      UpstreamMirrorPost.ingest(rows, account_scope: account_scope, observed_at: observed_at).map(&:id)
    end.then do |ids|
      posts = @scope.where(id: ids).index_by(&:id)
      ids.filter_map { |id| posts[id] }
    end
    if @posts.size == PAGE_SIZE
      if @query.match?(/(?:\A|\s)order:/i)
        @next_page = @page + 1 if @page < 750
      else
        @next_before = @posts.map(&:upstream_id).min
      end
    end
  rescue UpstreamMirror::Client::Error => error
    @notice = error.message
    show_saved(@scope)
  end

  def show
    id = Integer(params[:id])
    @post = @scope.current_identity.find_by(upstream_id: id)
    if @post.nil? || @post.checked_at.nil? || @post.checked_at < METADATA_MAX_AGE.ago
      begin
        observed_at = Time.current
        @post = if @post
                  @post.refresh!(client)
                else
                  UpstreamMirrorPost.ingest([client.post(id)], account_scope: account_scope, observed_at: observed_at).first
                end
      rescue UpstreamMirror::Client::Missing
        return head :not_found
      rescue UpstreamMirror::Client::Error => error
        return render plain: error.message, status: :service_unavailable unless @post

        @notice = error.message
      end
    end
    return head :not_found if @safe_mode && @post.rating != "s"

    @media = UpstreamMirror::MediaCache.new(@post)
    if @post.upstream_state == "available" &&
       %i[original preview].any? { |kind| @media.source(kind) && !@media.cached_asset(kind) }
      UpstreamMirrorCacheJob.enqueue(@post)
    end
    @artists = artists_for(@post)
  end

  def media
    id_field = @restricted ? :upstream_id : :native_post_id
    scope = @restricted ? @scope.current_identity : @scope
    post = scope.includes(:native_post).find_by!(id_field => params[:id])
    return head :not_found if CurrentUser.user.is_logged_out? && (post.hidden_from_guests? || !post.native_post)
    if post.native_post && (!post.native_post.visible? || !Security::Lockdown.post_visible?(post.native_post, CurrentUser.user))
      return head :not_found
    end
    cache = UpstreamMirror::MediaCache.new(post)
    kind = params[:kind].to_sym
    if UpstreamMirror::MediaCache::SAMPLE_KINDS.include?(kind)
      return head :not_found unless post.native_post&.has_sample?

      path = cache.fetch_sample!(kind)
      return head :not_found unless path

      @revalidate_derivative = true
      if path.is_a?(UpstreamMirror::MediaCache::Generated)
        return send_data(path.data, type: path.mime, disposition: "inline")
      end
      return serve_file(path, cache.type(kind, path), false)
    end

    path = cache.cached_asset(kind)
    path ||= cache.fetch_preview! if kind == :preview
    if path
      @revalidate_derivative = kind == :preview && !@restricted && params[:download] != "1"
      return serve_file(path, cache.type(kind, path), params[:download] == "1")
    end
    if kind == :original && post.cached_at && post.upstream_state == "available" && cache.source(kind)
      UpstreamMirrorCacheJob.enqueue(post, "original")
    end
    if kind == :original && !@restricted && post.upstream_state == "available" && post.media_health.dig(kind.to_s, "state") != "missing" && cache.source(kind)
      return redirect_to cache.source(kind), allow_other_host: true
    end

    head(post.upstream_state == "available" && post.media_health.dig(kind.to_s, "state") != "missing" && cache.source(kind) ? :service_unavailable : :not_found)
  rescue UpstreamMirror::Client::Missing
    head :not_found
  rescue UpstreamMirror::Client::Error
    head :service_unavailable
  end

  private

  def require_mirror
    head :not_found unless UpstreamMirror::Client.enabled?
  end

  def restricted_request?
    request.path_parameters[:restricted] == "1"
  end

  def set_scope
    @restricted = restricted_request?
    @safe_mode = CurrentUser.safe_mode?
    if @restricted
      @settings = UpstreamMirrorSetting.current
      head :forbidden unless @settings.encrypted_credentials
    end
    @scope = UpstreamMirrorPost.where(account_scope: account_scope)
    @scope = @scope.where(rating: "s") if @safe_mode
  end

  def account_scope
    @settings&.account_scope.to_s
  end

  def prevent_browser_cache
    response.headers["Cache-Control"] = "private, no-store"
  end

  def protect_site_response
    return super unless @revalidate_derivative && response.status.in?([200, 304])

    response.cache_control.replace(private: true, max_age: 0, must_revalidate: true)
    response.headers["Cache-Control"] = "private, max-age=0, must-revalidate"
  end

  def client
    @client ||= UpstreamMirror::Client.new(credentials: @settings&.credentials)
  end

  def record_visit
    UpstreamMirrorSetting.record_mirror_visit!
  end

  def show_saved(scope)
    @posts = scope.search_saved(@query, before_id: @before_id).order(upstream_id: :desc).limit(PAGE_SIZE + 1).to_a
    @next_before = @posts[PAGE_SIZE - 1].upstream_id if @posts.size > PAGE_SIZE
    @posts = @posts.first(PAGE_SIZE)
  end

  def artists_for(post)
    artists = post.artists
    return artists if post.artist_tags.any? || post.tag_names.empty?

    names = post.tag_names - UpstreamMirrorTag.where(name: post.tag_names).pluck(:name)
    return artists if names.empty? || post.upstream_state != "available"

    rows = client.artist_tags(names.take(100))
    UpstreamMirrorTag.ingest(rows)
    (artists + rows.map { |tag| tag.fetch("name") }).uniq.sort
  rescue UpstreamMirror::Client::Error
    artists
  end

  # Keep the same authorization checks and same-origin URLs as local media.
  def serve_object(asset, mime, download)
    size = asset.bytes
    response.headers["Accept-Ranges"] = "bytes"
    return if @revalidate_derivative && !stale?(etag: [asset.key, asset.etag])
    ranges = Rack::Utils.get_byte_ranges(request.get_header("HTTP_RANGE"), size)
    if ranges && ranges.size != 1
      response.headers["Content-Range"] = "bytes */#{size}"
      return head :range_not_satisfiable
    end
    range = ranges&.first
    if range
      self.status = 206
      response.headers["Content-Range"] = "bytes #{range.begin}-#{range.end}/#{size}"
    end
    response.headers["Content-Length"] = (range ? range.size : size).to_s
    response.headers["Content-Type"] = mime
    response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(
      disposition: download || mime == "application/octet-stream" ? "attachment" : "inline",
      filename: File.basename(asset.key).sub(/-(?:original|preview|sample(?:_webp)?)\./, ".")
    )
    self.response_body = Enumerator.new do |stream|
      asset.store.read(asset, range: range) { |chunk| stream << chunk } unless request.head?
    end
  end

  def serve_file(path, mime, download)
    return serve_object(path, mime, download) if path.is_a?(UpstreamMirror::ObjectStore::Asset)

    status_code, headers, body = Rack::Files.new(nil).serving(Rack::Request.new(request.env), path)
    headers.each { |key, value| response.headers[key] = value }
    response.headers["Accept-Ranges"] = "bytes"
    response.headers["Content-Type"] = mime unless response.headers["Content-Type"]&.start_with?("multipart/")
    response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(
      disposition: download || mime == "application/octet-stream" ? "attachment" : "inline",
      filename: File.basename(path).sub(/-(?:original|preview|sample(?:_webp)?)\./, ".")
    )
    self.status = status_code
    self.response_body = body
  end
end
