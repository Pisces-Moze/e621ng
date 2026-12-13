import "./v_posts";
import State from "@/utility/StateUtils";
import prefetchNextPage from "@/pages/posts/index/NextPagePrefetch";

State.onReady(prefetchNextPage);
