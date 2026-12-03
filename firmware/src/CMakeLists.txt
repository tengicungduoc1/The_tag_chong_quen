if("$ENV{CQV_WIFI_BUILD}" STREQUAL "1")
    set(wifi_sources "cqv_wifi.c" "cqv_wifi_core.c" "cqv_wifi_storage.c")
    set(wifi_deps esp_wifi esp_netif esp_event esp_http_client lwip)
endif()
idf_component_register(SRCS "main.c" "group.c" "ownership_esp.c" "claim3.c" "cq4.c" "cq4_history.c"
                            "cqv.c" "cqv_runtime.c" "cqv_modem.c" ${wifi_sources} INCLUDE_DIRS "."
                       REQUIRES bt nvs_flash esp_driver_gpio esp_driver_i2c esp_driver_ledc esp_driver_uart esp_pm esp_timer mbedtls
                       PRIV_REQUIRES ${wifi_deps})
