import "@/utility/Performance"; // Starts the app-wide performance timer

import $ from "jquery";
window["jQuery"] = $;
window["$"] = $;

import Rails from "@rails/ujs";
import startThumbnailLoading from "@/components/ThumbnailLoading";
import State from "@/utility/StateUtils";
Rails.start();

// Common imports for all controllers
import "@/core/Analytics";
import "@/core/AuthOverlay";
import "@/core/AvatarLoading";
import "@/core/common";
import "@/core/CopyButton";
import "@/core/DTextExtras";
import "@/core/DTextFormatterLoader";
import { getE621Instance } from "@/core/E621Global";
import "@/core/Navigation";
import ModernUi from "@/core/ModernUi";
import "@/core/news_updates";
import "@/core/PaginatorFastTravel";
import "@/core/RegionNotice";
import "@/core/SavedSearchBadge";
import "@/core/themes";
import "@/core/TOSWarning";
import "@/core/user_warning"; // Realistically, should only be on specific pages
import Logger from "@/utility/Logger";
import ToastManager from "@/utility/Toast";

Logger.log("Loading");
getE621Instance();
ToastManager.bootstrap();
ModernUi.bootstrap();
State.onReady(startThumbnailLoading);

