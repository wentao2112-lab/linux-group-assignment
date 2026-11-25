FROM nginx:latest

ARG BUILD_FAIL=0
RUN if [ "$BUILD_FAIL" = "1" ]; then echo 'intentional P02 build failure' >&2; exit 23; fi
COPY server.sh /server.sh
RUN chmod 755 /server.sh
EXPOSE 8080
