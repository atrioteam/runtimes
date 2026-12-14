#!/bin/bash


# remove vite hot file on container stop
cleanup() {

    rm public/hot || true

    # ensure assets are built on exit
    npm run build
}

#Trap SIGTERM
trap cleanup SIGTERM SIGKILL

# install dependencies
npm install

# remove vite hot file on start
rm public/hot || true

# vite mode, watch vs dev (COMPOSE_VITE_MODE nel .env; se manca: dev)
VITE_MODE="${VITE_MODE:-dev}"
echo "Vite is going to run in $VITE_MODE mode"

if [ "$VITE_MODE" == 'watch' ]; then
    npm run watch &
elif [ "$VITE_MODE" == 'dev' ]; then
    npm run dev &
else
    echo "VITE_MODE non valido: '$VITE_MODE' (valori ammessi: dev, watch)" >&2
    exit 1
fi


#Wait
wait $!
