# The nginx project's non-root build of the same nginx: runs as uid 101,
# listens on 8080 (non-root can't bind 80), keeps its pid and temp files
# under /tmp.
FROM nginxinc/nginx-unprivileged:1.25.5

# Copy custom Nginx configuration
COPY default.conf /etc/nginx/conf.d/default.conf
