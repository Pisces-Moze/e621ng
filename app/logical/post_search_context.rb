# frozen_string_literal: true

class PostSearchContext
  MAX_NEIGHBOR_PAGES = 5

  attr_reader :post, :browse_page

  def initialize(params, query:)
    tags = query
    id = Integer(params[:id], exception: false)
    raise ActiveRecord::RecordNotFound unless id&.positive?

    if params[:browse_page].present? || TagQuery.has_metatag?(tags, "order")
      @post = ordered_neighbor(tags, id, params)
      return if @post
    end

    pagination_mode = -"#{params[:seq] == 'prev' ? 'a' : 'b'}#{params[:id]}"
    @post = Post.tag_match(tags).paginate(pagination_mode, limit: 1).first || Post.find(id)
  end

  private

  def ordered_neighbor(tags, id, params)
    @browse_page = params[:browse_page].to_s.to_i.clamp(1, Danbooru.config.max_numbered_pages)
    step = params[:seq] == "prev" ? -1 : 1
    limit = Integer(params[:browse_limit].to_s, exception: false)&.clamp(1, Danbooru.config.max_per_page)
    current = ordered_page(tags, @browse_page, limit)
    position = current.index { |record| record.id == id }
    return unless position

    neighbor = step == 1 ? current.drop(position + 1).find { |record| navigable?(record) } :
                          current.take(position).reverse.find { |record| navigable?(record) }
    return neighbor if neighbor

    last_page = current.respond_to?(:max_numbered_pages) ? current.max_numbered_pages : Danbooru.config.max_numbered_pages
    1.upto(MAX_NEIGHBOR_PAGES) do |distance|
      other_page = @browse_page + step * distance
      break unless other_page.between?(1, last_page)

      neighbors = ordered_page(tags, other_page, limit)
      break if neighbors.empty? && step == 1

      neighbors = neighbors.reverse if step == -1
      neighbor = neighbors.find { |record| record.id != id && navigable?(record) }
      if neighbor
        @browse_page = other_page
        return neighbor
      end
    end
    current.fetch(position)
  end

  def ordered_page(tags, page, limit)
    Post.tag_match(tags).paginate_posts(page, limit: limit)
  end

  def navigable?(post)
    post.visible? && Security::Lockdown.post_visible?(post, CurrentUser.user)
  end
end
