#!/usr/bin/env bash
# The servers that tests/sql runs its suite on, beside SQLite: PostgreSQL, MySQL and MariaDB in Docker, each with TLS by a
# certificate of an authority made here, and a second authority that signed nothing, for the refusal of TLS.
#   tools/sql-servers.sh start DIR   makes the certificates in DIR, starts the three, waits for them, and prints the
#                                    variables that tools/test.sh passes to tests/sql (export them, or append to $GITHUB_ENV)
#   tools/sql-servers.sh stop        removes the three containers and their data
# The images are pinned to a version; the ports are 127.0.0.1:55432, 33306 and 33307, the user cesia / cesia-pw, the
# database cesia. MySQL logs in with caching_sha2_password, its default; PostgreSQL with SCRAM-SHA-256, its default. The
# user cesia_cert logs in by the certificate client.crt of DIR (and the password cert-pw on MySQL and MariaDB).
set -eu
pg_image=postgres:18.7
mysql_image=mysql:8.4.13.1
mariadb_image=mariadb:11.8.10
names="cesia-test-postgres cesia-test-mysql cesia-test-mariadb"

case "${1:-}" in
stop)
  docker rm -fv $names > /dev/null 2>&1 || true
  exit 0
  ;;
start)
  dir=$(mkdir -p "${2:?usage: tools/sql-servers.sh start DIR}" && cd "$2" && pwd)
  ;;
*)
  sed -n '2,9p' "$0"
  exit 2
  ;;
esac

# The authority, the server's certificate for localhost and 127.0.0.1, and another authority.
cd "$dir"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj /CN=cesia-test-ca -keyout ca.key -out ca.crt 2> /dev/null
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj /CN=other-ca -keyout other.key -out other.crt 2> /dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=localhost -keyout server.key -out server.csr 2> /dev/null
printf 'subjectAltName=DNS:localhost,IP:127.0.0.1\nbasicConstraints=CA:FALSE\n' > ext.cnf
openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 -extfile ext.cnf -out server.crt 2> /dev/null
# A client's certificate, for the user cesia_cert, who logs in by it: PostgreSQL's cert method, MySQL's REQUIRE X509.
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=cesia_cert -keyout client.key -out client.csr 2> /dev/null
printf 'basicConstraints=CA:FALSE\nextendedKeyUsage=clientAuth\n' > client.cnf
openssl x509 -req -in client.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 30 -extfile client.cnf -out client.crt 2> /dev/null
printf 'local all all trust\nhostssl all cesia_cert all cert\nhost all all all scram-sha-256\n' > pg_hba.conf
chmod 644 ca.crt other.crt server.crt server.key client.crt pg_hba.conf
chmod 600 client.key

docker rm -fv $names > /dev/null 2>&1 || true
# Each server reads its key as its own user (uid 999), mode 600: copied at its start from the folder mounted read-only.
copy='install -d -o 999 -g 999 -m 700 /run/tls && install -o 999 -g 999 -m 600 /tls-src/* /run/tls/'
mounts=()
for f in ca.crt server.crt server.key pg_hba.conf; do mounts+=(-v "$dir/$f:/tls-src/$f:ro"); done
docker run -d --name cesia-test-postgres --memory 768m -p 127.0.0.1:55432:5432 "${mounts[@]}" \
  -e POSTGRES_USER=cesia -e POSTGRES_PASSWORD=cesia-pw -e POSTGRES_DB=cesia --entrypoint /bin/sh "$pg_image" \
  -c "$copy && exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/run/tls/server.crt -c ssl_key_file=/run/tls/server.key -c ssl_ca_file=/run/tls/ca.crt -c hba_file=/run/tls/pg_hba.conf" > /dev/null
for server in mysql mariadb; do
  image=$mysql_image port=33306 daemon=mysqld env=MYSQL
  [ $server = mariadb ] && image=$mariadb_image port=33307 daemon=mariadbd env=MARIADB
  docker run -d --name cesia-test-$server --memory 768m -p 127.0.0.1:$port:3306 "${mounts[@]}" \
    -e ${env}_ROOT_PASSWORD=root-pw -e ${env}_DATABASE=cesia -e ${env}_USER=cesia -e ${env}_PASSWORD=cesia-pw \
    --entrypoint /bin/sh "$image" \
    -c "$copy && exec docker-entrypoint.sh $daemon --ssl-ca=/run/tls/ca.crt --ssl-cert=/run/tls/server.crt --ssl-key=/run/tls/server.key" > /dev/null
done

# Ready when each answers a query as cesia over TCP, at most three minutes.
ready() {
  case $1 in
  postgres) docker exec -e PGPASSWORD=cesia-pw cesia-test-postgres psql -h 127.0.0.1 -U cesia -d cesia -tAc 'select 1' ;;
  mysql) docker exec cesia-test-mysql mysql -h 127.0.0.1 -ucesia -pcesia-pw cesia -NBe 'select 1' ;;
  mariadb) docker exec cesia-test-mariadb mariadb -h 127.0.0.1 -ucesia -pcesia-pw cesia -NBe 'select 1' ;;
  esac
} > /dev/null 2>&1
for server in postgres mysql mariadb; do
  waited=0
  until ready $server; do
    waited=$((waited + 2))
    if [ $waited -gt 180 ]; then
      echo "tools/sql-servers.sh: $server is not ready after 3 minutes" >&2
      docker logs --tail 30 cesia-test-$server >&2
      exit 1
    fi
    sleep 2
  done
done
# The user of the client's certificate: its name is the certificate's; MySQL and MariaDB ask a password too.
docker exec cesia-test-postgres psql -U cesia -d cesia -qc 'create role cesia_cert login' > /dev/null
for server in mysql mariadb; do
  client=mysql
  [ $server = mariadb ] && client=mariadb
  docker exec cesia-test-$server $client -uroot -proot-pw -e "create user cesia_cert identified by 'cert-pw' require x509; grant all on cesia.* to cesia_cert" > /dev/null 2>&1
done
echo "CESIA_TEST_POSTGRES=postgres://cesia:cesia-pw@127.0.0.1:55432/cesia"
echo "CESIA_TEST_MYSQL=mysql://cesia:cesia-pw@127.0.0.1:33306/cesia"
echo "CESIA_TEST_MARIADB=mysql://cesia:cesia-pw@127.0.0.1:33307/cesia"
echo "CESIA_TEST_TLS=$dir"
