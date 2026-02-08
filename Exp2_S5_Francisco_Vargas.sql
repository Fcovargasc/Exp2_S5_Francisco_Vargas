SET SERVEROUTPUT ON;
DECLARE
  -- Registro PL/SQL para detalle transacción
  TYPE rec_detalle IS RECORD (
    numrun NUMBER(10), dvrun VARCHAR2(1), nro_tarjeta NUMBER(30), nro_transaccion NUMBER(10),
    fecha_transaccion DATE, tipo_transaccion VARCHAR2(40), monto_transaccion NUMBER(10)
  );
  v_detalle rec_detalle;
  
  -- Cursor DETALLE: transacciones individuales CATB 2026 (orden fecha/tarjeta)
  CURSOR c_detalle IS
    SELECT c.numrun, c.dvrun, t.nro_tarjeta, t.nro_transaccion, t.fecha_transaccion,
           CASE WHEN UPPER(tt.nombre_tptran_tarjeta) LIKE '%AVANCE%' AND UPPER(tt.nombre_tptran_tarjeta) NOT LIKE '%SUPER%' 
                THEN 'Avance en Efectivo' ELSE 'Súper Avance en Efectivo' END tipo_transaccion,
           t.monto_total_transaccion monto_transaccion
    FROM cliente c JOIN tarjeta_cliente tc ON c.numrun = tc.numrun
    JOIN transaccion_tarjeta_cliente t ON tc.nro_tarjeta = t.nro_tarjeta
    JOIN tipo_transaccion_tarjeta tt ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
    JOIN producto p ON tt.cod_producto = p.cod_producto
    WHERE p.nombre_producto LIKE '%CATB%' AND TO_CHAR(t.fecha_transaccion,'YYYY') = '2026'
    ORDER BY t.fecha_transaccion, t.nro_tarjeta;
  
  -- Cursor RESUMEN: totales por mes/tipo 2026 (orden mes/tipo)
  CURSOR c_resumen IS
    SELECT EXTRACT(YEAR FROM t.fecha_transaccion)||LPAD(EXTRACT(MONTH FROM t.fecha_transaccion),2,'0') mes_anno,
           CASE WHEN UPPER(tt.nombre_tptran_tarjeta) LIKE '%AVANCE%' AND UPPER(tt.nombre_tptran_tarjeta) NOT LIKE '%SUPER%' 
                THEN 'Avance en Efectivo' ELSE 'Súper Avance en Efectivo' END tipo_transaccion,
           SUM(t.monto_total_transaccion) monto_total_transacciones, 0 aporte_total_abif
    FROM cliente c JOIN tarjeta_cliente tc ON c.numrun = tc.numrun
    JOIN transaccion_tarjeta_cliente t ON tc.nro_tarjeta = t.nro_tarjeta
    JOIN tipo_transaccion_tarjeta tt ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
    JOIN producto p ON tt.cod_producto = p.cod_producto
    WHERE p.nombre_producto LIKE '%CATB%' AND TO_CHAR(t.fecha_transaccion,'YYYY') = '2026'
    GROUP BY EXTRACT(YEAR FROM t.fecha_transaccion)||LPAD(EXTRACT(MONTH FROM t.fecha_transaccion),2,'0'),
             CASE WHEN UPPER(tt.nombre_tptran_tarjeta) LIKE '%AVANCE%' AND UPPER(tt.nombre_tptran_tarjeta) NOT LIKE '%SUPER%' 
                  THEN 'Avance en Efectivo' ELSE 'Súper Avance en Efectivo' END
    ORDER BY 1,2;
  
  -- Variables control y cálculo
  v_cont NUMBER := 0;      -- Contador registros procesados
  v_total NUMBER;          -- Total esperado (commit condicional)
  v_porc NUMBER(2);        -- % aporte SBIF
  v_aporte NUMBER(10,2);   -- Aporte calculado
  ex_no_trans EXCEPTION;   -- Excepción sin transacciones

BEGIN
  --Truncar tablas destino
  EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_APORTE_SBIF';
  EXECUTE IMMEDIATE 'TRUNCATE TABLE RESUMEN_APORTE_SBIF';
  
  --Contar total esperado para validación commit
  SELECT COUNT(*) INTO v_total FROM transaccion_tarjeta_cliente t
  JOIN tipo_transaccion_tarjeta tt ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
  JOIN producto p ON tt.cod_producto = p.cod_producto
  WHERE p.nombre_producto LIKE '%CATB%' AND TO_CHAR(t.fecha_transaccion,'YYYY') = '2026';
  
  IF v_total = 0 THEN RAISE ex_no_trans; END IF;
  
  --Procesar DETALLE (cursor FOR)
  FOR v_reg IN c_detalle LOOP
    v_detalle := v_reg;
    
    -- Calcular aporte SBIF por tramos (PL/SQL, no SELECT)
    BEGIN
      SELECT porc_aporte_sbif INTO v_porc FROM TRAMO_APORTE_SBIF
      WHERE v_detalle.monto_transaccion BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav
      FETCH FIRST 1 ROW ONLY;
      v_aporte := v_detalle.monto_transaccion * (v_porc / 100);
    EXCEPTION WHEN NO_DATA_FOUND THEN v_aporte := 0;
    END;
    
    -- Insertar DETALLE
    INSERT INTO DETALLE_APORTE_SBIF VALUES (
      v_detalle.numrun, v_detalle.dvrun, v_detalle.nro_tarjeta, v_detalle.nro_transaccion,
      v_detalle.fecha_transaccion, v_detalle.tipo_transaccion, 
      v_detalle.monto_transaccion, ROUND(v_aporte,0)
    );
    v_cont := v_cont + 1;
  END LOOP;
  
  --Procesar RESUMEN
  FOR v_reg IN c_resumen LOOP
    -- Calcular aporte total mes/tipo
    SELECT ROUND(SUM(t.monto_total_transaccion * NVL(ta.porc_aporte_sbif/100,0)),0)
    INTO v_aporte
    FROM transaccion_tarjeta_cliente t 
    JOIN tipo_transaccion_tarjeta tt ON t.cod_tptran_tarjeta = tt.cod_tptran_tarjeta
    JOIN producto p ON tt.cod_producto = p.cod_producto
    LEFT JOIN TRAMO_APORTE_SBIF ta ON t.monto_total_transaccion BETWEEN ta.tramo_inf_av_sav AND ta.tramo_sup_av_sav
    WHERE EXTRACT(YEAR FROM t.fecha_transaccion)||LPAD(EXTRACT(MONTH FROM t.fecha_transaccion),2,'0') = v_reg.mes_anno
      AND p.nombre_producto LIKE '%CATB%'
      AND CASE WHEN UPPER(tt.nombre_tptran_tarjeta) LIKE '%AVANCE%' AND UPPER(tt.nombre_tptran_tarjeta) NOT LIKE '%SUPER%' 
               THEN 'Avance en Efectivo' ELSE 'Súper Avance en Efectivo' END = v_reg.tipo_transaccion;
    
    INSERT INTO RESUMEN_APORTE_SBIF VALUES (
      v_reg.mes_anno, v_reg.tipo_transaccion, v_reg.monto_total_transacciones, v_aporte
    );
  END LOOP;
  
  --Commit condicional 
  IF v_cont = v_total THEN 
    COMMIT; 
    DBMS_OUTPUT.PUT_LINE('EXITO: ' || v_cont || ' registros procesados correctamente');
  ELSE 
    ROLLBACK; 
    DBMS_OUTPUT.PUT_LINE('ERROR: ' || v_cont || ' de ' || v_total);
  END IF;

EXCEPTION
  WHEN ex_no_trans THEN 
    ROLLBACK; 
    DBMS_OUTPUT.PUT_LINE('? Sin transacciones CATB 2026');
  WHEN OTHERS THEN 
    ROLLBACK; 
    DBMS_OUTPUT.PUT_LINE('? Error: ' || SQLERRM);
END;
/

-- 1. DETALLE_APORTE_SBIF (como Figura 1)
SELECT numrun, dvrun, nro_tarjeta, nro_transaccion, 
       TO_CHAR(fecha_transaccion, 'DD/MM/YYYY') fecha_transaccion,
       tipo_transaccion, monto_transaccion, aporte_sbif
FROM DETALLE_APORTE_SBIF 
ORDER BY fecha_transaccion, nro_tarjeta;

-- 2. RESUMEN_APORTE_SBIF (como Figura 2)  
SELECT mes_anno, tipo_transaccion, 
       monto_total_transacciones, aporte_total_abif
FROM RESUMEN_APORTE_SBIF 
ORDER BY mes_anno, tipo_transaccion;