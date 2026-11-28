-- Проектирование и гранулярность факта

/*Одна строка FactSales = одна позиция продажи (order line), а не заказ. 
Заказ может содержать несколько позиций (разные товары, разное количество), и order_id будет повторяться в нескольких строках.
Ключ строки — суррогатный SaleLineID (уникальный для каждой позиции). 
Бизнес-ключ — (OrderID, LineNumber). OrderID в одиночку не уникален и не может быть ключом факта.

Возврат — это отдельная операция, которая ссылается на исходную позицию (SaleLineID), а не на заказ. 
Один заказ может иметь несколько возвратов по разным позициям, и каждый возврат уменьшает выручку только своей позиции.

Структура таблицы факта:
FactSalesLine (позиция продажи):

Поле	        Тип	    Описание
SaleLineID	    int PK	Суррогатный ключ позиции
OrderID	        int	    Бизнес-ключ заказа (повторяется)
LineNumber	    int	    Номер позиции в заказе
DateKey	        int	    Дата отгрузки/признания выручки
ProductKey	    int	    Товар
Quantity	    int	    Количество в позиции
Amount	        decimal	Сумма позиции (без НДС)
Cost	        decimal	Себестоимость позиции
Уникальность: UNIQUE(SaleLineID), UNIQUE(OrderID, LineNumber).

FactReturnLine (возврат позиции):
Поле	        Тип	    Описание
ReturnLineID	int PK	Суррогатный ключ возврата
SaleLineID	    int FK	Ссылка на исходную позицию
ReturnDateKey	int	    Дата возврата (когда уменьшаем выручку)
ReturnQuantity	int  	Количество возвращённого
ReturnAmount	decimal	Сумма возврата (частичная или полная)
Уникальность: UNIQUE(ReturnLineID). SaleLineID может повторяться (несколько частичных возвратов по одной позиции).

Связь «возврат → продажа»
Возврат не суммируется с продажей по заказу. Он вычитается из конкретной позиции:*/

-- Выручка позиции с учётом возвратов
SELECT
    s.SaleLineID,
    s.OrderID,
    s.LineNumber,
    s.Quantity AS sold_qty,
    COALESCE(r.returned_qty, 0) AS returned_qty,
    s.Quantity - COALESCE(r.returned_qty, 0) AS net_qty,
    s.Amount - COALESCE(r.returned_amount, 0) AS net_amount
FROM FactSalesLine s
LEFT JOIN (
    SELECT SaleLineID,
        SUM(ReturnQuantity) AS returned_qty,
        SUM(ReturnAmount) AS returned_amount
    FROM FactReturnLine
    GROUP BY SaleLineID
) r ON s.SaleLineID = r.SaleLineID;

/*Ключевой момент: возврат привязан к SaleLineID, поэтому:
Частичный возврат уменьшает количество и сумму только этой позиции.
Если в заказе две позиции (ноутбук и мышь), возврат мыши не затрагивает ноутбук.
Повторные возвраты по одной позиции суммируются в подзапросе.

Вывод: гранулярность факта должна быть самой детальной из нужных разрезов (позиция), а агрегаты по заказу считаются через SUM по SaleLineID с группировкой по OrderID. 
Нельзя хранить сумму заказа в каждой строке позиции — это нарушает аддитивность.