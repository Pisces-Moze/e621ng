# frozen_string_literal: true

class HelpController < ApplicationController
  respond_to :html, :json
  helper :wiki_pages
  before_action :admin_only, except: %i[index show list guide]

  def guide
    render :guide
  end

  def index
    @help = HelpPage.find_by(name: Danbooru.config.help_landing_page)

    if @help.nil?
      return render :guide, formats: [:html] unless request.format.json?

      return render_expected_error(404, "帮助页面不存在")
    end

    respond_with(@help) do |format|
      format.html { render :show }
    end
  end

  def show
    if params[:id] =~ /\A\d+\Z/
      @help = HelpPage.find(params[:id])
    else
      @help = HelpPage.find_by(name: params[:id])
    end
    if @help.nil?
      return redirect_to help_pages_path unless request.format.json?

      return render_expected_error(404, "帮助页面不存在")
    end

    respond_with(@help)
  end

  def new
    @help = HelpPage.new
    respond_with(@help)
  end

  def edit
    @help = HelpPage.find(params[:id])
    respond_with(@help)
  end

  def create
    @help = HelpPage.create(help_params)
    flash[:notice] = "帮助条目已创建" if @help.valid?
    respond_with(@help)
  end

  def update
    @help = HelpPage.find(params[:id])
    @help.update(help_params)
    flash[:notice] = "帮助条目已更新" if @help.valid?
    respond_with(@help)
  end

  def destroy
    @help = HelpPage.find(params[:id])
    @help.destroy
    respond_with(@help)
  end

  def list
    @help_pages = HelpPage.help_index
    respond_with(@help_pages) do |format|
      format.json { render json: @help_pages.to_json }
    end
  end

  private

  def help_params
    params.require(:help_page).permit(%i[name wiki_page related title])
  end
end
